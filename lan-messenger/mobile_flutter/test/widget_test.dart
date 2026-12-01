import 'package:flutter_test/flutter_test.dart';
import 'package:lan_messenger_mobile/main.dart';

void main() {
  testWidgets('App renders MeshChat title', (WidgetTester tester) async {
    await tester.pumpWidget(const LanMessengerApp());
    expect(find.text('MeshChat'), findsOneWidget);
  });
}
