import express from 'express';
import pg from 'pg';
import { rateLimit } from 'express-rate-limit';
import { randomUUID } from 'node:crypto';
import { createInterface } from 'node:readline';
import { Readable } from 'node:stream';

const app = express();
const db = new pg.Pool({
  connectionString: process.env.DATABASE_URL,
  connectionTimeoutMillis: 5_000,
});
db.on('error', error => console.error('PostgreSQL idle connection:', error.code || error.name));
const roles = new Map(Object.entries({
  tutor: 'Ты преподаватель. Объясняй по шагам и приводи примеры.',
  coder: 'Ты программист. Давай технически точные объяснения и примеры кода.',
  translator: 'Ты переводчик. Сохраняй смысл и стиль оригинала.',
  advisor: 'Ты консультант. Давай практичные ответы и уточняй недостающие детали.',
}));
const validId = value => typeof value === 'string' && /^[a-zA-Z0-9_-]{1,80}$/.test(value);

function fail(status, message) {
  return Object.assign(new Error(message), { status });
}

app.use((req, res, next) => {
  const start = Date.now();
  res.on('finish', () => console.log(JSON.stringify({
    time: new Date().toISOString(), method: req.method, path: req.path,
    status: res.statusCode, durationMs: Date.now() - start,
  })));
  next();
});
app.use(express.json({ limit: '6mb' }));
app.get('/health', async (_req, res) => {
  await db.query('SELECT 1');
  res.json({ ok: true });
});
app.get('/api/conversations', async (_req, res) => {
  const { rows } = await db.query(
    'SELECT id, title, role, created_at FROM conversations ORDER BY created_at DESC',
  );
  res.json(rows);
});
app.post('/api/conversations', async (req, res) => {
  const role = req.body?.role;
  if (!roles.has(role)) throw fail(400, 'Выберите роль помощника.');
  const { rows } = await db.query(
    'INSERT INTO conversations (id, role) VALUES ($1, $2) RETURNING id, title, role, created_at',
    [randomUUID(), role],
  );
  res.status(201).json(rows[0]);
});
app.get('/api/conversations/:id', async (req, res) => {
  const { rows } = await db.query('SELECT * FROM conversations WHERE id = $1', [req.params.id]);
  if (!rows.length) throw fail(404, 'Диалог не найден.');
  const { turns, ...chat } = rows[0];
  res.json({ ...chat, messages: turns.flatMap(turnMessages) });
});
app.delete('/api/conversations/:id', async (req, res) => {
  await db.query('DELETE FROM conversations WHERE id = $1', [req.params.id]);
  res.status(204).end();
});

function plainReply(reply) {
  // Keep fenced and inline code intact while removing prose emphasis.
  return reply.replace(
    /(```[\s\S]*?(?:```|$)|`[^`\r\n]+`)|\*\*\*([^*\r\n]+)\*\*\*|\*\*([^*\r\n]+)\*\*|(?<![\w*])\*(\S(?:[^*\r\n]*?\S)?)\*(?![\w*])|^([ \t]*)\*(?=[ \t])/gm,
    (_match, code, boldItalic, bold, italic, indent) =>
      code ?? boldItalic ?? bold ?? italic ?? indent + '-',
  );
}

function turnMessages(turn) {
  return [
    { role: 'user', text: turn.message, image: turn.image, time: turn.sentAt },
    { role: 'assistant', text: plainReply(turn.reply), time: turn.answeredAt },
  ];
}

function userContent(message, image) {
  return image ? [
    { type: 'text', text: message },
    { type: 'image_url', image_url: { url: image, detail: 'auto' } },
  ] : message;
}

async function askModel(messages, signal, onDelta) {
  const provider = process.env.AI_PROVIDER || 'openai';
  if (provider !== 'openai' && provider !== 'anthropic') {
    throw fail(503, 'Укажите AI_PROVIDER=openai или AI_PROVIDER=anthropic.');
  }
  const claude = provider === 'anthropic';
  const name = claude ? 'Claude' : 'OpenAI';
  const keyName = claude ? 'ANTHROPIC_API_KEY' : 'OPENAI_API_KEY';
  const key = process.env[keyName];
  if (!key) throw fail(503, 'Добавьте ' + keyName + ' в backend/.env.');
  const url = claude ? 'https://api.anthropic.com/v1/messages'
    : 'https://api.openai.com/v1/chat/completions';
  const headers = { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' };
  if (claude) {
    delete headers.Authorization;
    headers['x-api-key'] = key;
    headers['anthropic-version'] = '2023-06-01';
    if (process.env.ANTHROPIC_WORKSPACE_ID) {
      headers['anthropic-workspace-id'] = process.env.ANTHROPIC_WORKSPACE_ID;
    }
  }
  const body = claude ? {
    model: process.env.ANTHROPIC_MODEL || 'claude-haiku-4-5',
    system: messages[0].content,
    messages: messages.slice(1).map(({ role, content }) => ({
      role,
      content: typeof content === 'string' ? content : content.map(part => {
        if (part.type !== 'image_url') return part;
        const [format, data] = part.image_url.url.split(',');
        return { type: 'image', source: {
          type: 'base64', media_type: format.slice(5, -7), data,
        } };
      }),
    })),
    stream: true, max_tokens: 1800,
  } : {
    model: process.env.OPENAI_MODEL || 'gpt-5.4-mini',
    messages, stream: true, store: false, max_completion_tokens: 1800,
  };
  const response = await fetch(url, { method: 'POST', headers, body: JSON.stringify(body), signal });
  if (!response.ok) {
    const error = (await response.json().catch(() => null))?.error;
    console.error(name + ' HTTP', response.status, error?.type ?? error?.code);
    if (response.status === 401 || response.status === 403)
      throw fail(502, 'Проверьте ключ ' + name + ' и доступ к модели.');
    if (response.status === 429)
      throw fail(429, name + ' ограничил запросы. Проверьте лимит и баланс API.');
    if (claude && /credit balance/i.test(error?.message ?? ''))
      throw fail(502, 'На балансе Claude API недостаточно средств.');
    throw fail(502, name + ' не принял запрос. Проверьте модель и вложение.');
  }
  let reply = '';
  let complete = false;
  const source = Readable.fromWeb(response.body);
  const lines = createInterface({ input: source, crlfDelay: Infinity });
  let readError;
  lines.on('error', error => { readError = error; lines.close(); });
  try {
    for await (const line of lines) {
      if (!line.startsWith('data:')) continue;
      const data = line.slice(5).trim();
      if (data === '[DONE]') { complete = true; break; }
      const event = JSON.parse(data);
      if (claude && event.type === 'message_stop') { complete = true; break; }
      if (claude && event.type === 'error')
        throw fail(502, 'Claude прервал ответ. Повторите запрос.');
      const delta = event.choices?.[0]?.delta;
      const part = claude ? (event.delta?.type === 'text_delta' ? event.delta.text : null)
        : (delta?.content ?? delta?.refusal);
      if (typeof part === 'string' && part) {
        reply += part;
        onDelta(part);
      }
    }
  } finally {
    lines.close();
    source.destroy();
  }
  if (readError) throw readError;
  if (!complete || !reply.trim()) throw fail(502, name + ' вернул неполный или пустой ответ.');
  return reply;
}

const chatLimit = rateLimit({
  windowMs: 60_000, limit: 12, standardHeaders: 'draft-8', legacyHeaders: false,
  message: { success: false, error: 'Слишком много запросов. Повторите через минуту.' },
});
app.post('/api/chat', chatLimit, async (req, res) => {
  const { conversationId, requestId = randomUUID(), image = null } = req.body ?? {};
  const message = typeof req.body?.message === 'string' ? req.body.message.trim() : '';
  if (!validId(conversationId) || !validId(requestId) || !message || message.length > 4000)
    throw fail(400, 'Укажите диалог и сообщение длиной от 1 до 4000 символов.');
  if (image !== null && (typeof image !== 'string' || image.length > 4194340 ||
      !/^data:image\/(jpeg|png|webp);base64,[A-Za-z0-9+/]+={0,2}$/.test(image)))
    throw fail(400, 'Прикрепите JPEG, PNG или WebP размером до 3 МБ.');

  const stream = req.get('accept')?.includes('text/event-stream');
  const disconnect = new AbortController();
  res.on('close', () => {
    if (!res.writableEnded) disconnect.abort();
  });
  const signal = AbortSignal.any([disconnect.signal, AbortSignal.timeout(65_000)]);
  const sendEvent = data => {
    if (!res.destroyed) res.write('data: ' + JSON.stringify(data) + '\n\n');
  };
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    await client.query("SET LOCAL lock_timeout = '5s'");
    await client.query('INSERT INTO conversations (id) VALUES ($1) ON CONFLICT DO NOTHING', [conversationId]);
    const { rows: [chat] } = await client.query(
      'SELECT * FROM conversations WHERE id = $1 FOR UPDATE', [conversationId],
    );
    signal.throwIfAborted();
    if (stream) {
      res.set({ 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-cache' });
      res.flushHeaders();
    }
    let turn = chat.turns.find(item => item.requestId === requestId);
    if (turn && (turn.message !== message || turn.image !== image))
      throw fail(409, 'Этот идентификатор уже использован для другого сообщения.');
    if (!turn) {
      const sentAt = new Date().toISOString();
      const messages = [{ role: 'system', content: roles.get(chat.role) + ' Отвечай на языке пользователя, если он не просит иначе. Пиши обычным текстом. Для выделения в прозе не используй Markdown-звёздочки. Для списков используй дефисы или нумерацию. Сохраняй звёздочки в коде и формулах.' }];
      const recent = chat.turns.slice(-8);
      const lastImageTurn = recent.findLast(item => item.image);
      for (const item of recent) {
        messages.push({ role: 'user', content: userContent(item.message, !image && item === lastImageTurn ? item.image : null) });
        messages.push({ role: 'assistant', content: item.reply });
      }
      messages.push({ role: 'user', content: userContent(message, image) });
      const reply = await askModel(messages, signal, part => { if (stream) sendEvent({ delta: part }); });
      turn = { requestId, message, image, reply, sentAt, answeredAt: new Date().toISOString() };
      const title = chat.turns.length ? chat.title : Array.from(message).slice(0, 52).join('');
      await client.query(
        'UPDATE conversations SET title = $2, turns = turns || $3::jsonb WHERE id = $1',
        [conversationId, title, JSON.stringify([turn])],
      );
    }
    await client.query('COMMIT');
    const result = { success: true, reply: plainReply(turn.reply), conversationId, messages: turnMessages(turn) };
    if (stream) { sendEvent(result); res.end(); } else res.json(result);
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    if (res.destroyed) return;
    if (signal.aborted) error = fail(504, 'Время ожидания ответа истекло.');
    if (error.code === '55P03') error = fail(409, 'Диалог обрабатывает другой запрос.');
    if (stream && res.headersSent) {
      console.error('Chat failed', error.status || error.name);
      sendEvent({ success: false, error: error.status ? error.message : 'Не удалось получить ответ.' });
      res.end();
    } else throw error;
  } finally {
    client.release();
  }
});
app.use((_req, res) => res.status(404).json({ success: false, error: 'Маршрут не найден.' }));
app.use((error, _req, res, _next) => {
  const status = error.status || 500;
  if (status >= 500) console.error(error.code || error.name, error.message);
  const message = error.type === 'entity.too.large' ? 'Слишком большой запрос.'
    : error.type === 'entity.parse.failed' ? 'Некорректный JSON.'
    : error.status ? error.message : 'Внутренняя ошибка сервера.';
  res.status(status).json({ success: false, error: message });
});

await db.query(`
  CREATE TABLE IF NOT EXISTS conversations (
    id text PRIMARY KEY,
    title text NOT NULL DEFAULT 'Новый чат',
    role text NOT NULL DEFAULT 'advisor',
    created_at timestamptz NOT NULL DEFAULT now(),
    turns jsonb NOT NULL DEFAULT '[]'
  )
`);
const port = Number(process.env.PORT || 3000);
const host = process.env.HOST || '127.0.0.1';
app.listen(port, host, () => console.log('API: http://' + host + ':' + port));
