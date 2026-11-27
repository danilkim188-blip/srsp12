import 'package:flutter_test/flutter_test.dart';
import 'package:my_ai_assistant/chat_state.dart';
import 'package:my_ai_assistant/main.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Welcome opens the assistant role picker', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ChatState(preferences),
        child: const AssistantApp(),
      ),
    );

    expect(find.text('Мой AI-помощник'), findsOneWidget);
    await tester.tap(find.text('Начать общение'));
    await tester.pumpAndSettle();

    expect(find.text('Роль помощника'), findsOneWidget);
    for (final role in roleNames.values) {
      expect(find.text(role), findsOneWidget);
    }
  });
}