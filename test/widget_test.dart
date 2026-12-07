
import 'package:flutter_test/flutter_test.dart';
import 'package:omlet_reborn/main.dart';

void main() {
  testWidgets('Omlet Reborn app test', (WidgetTester tester) async {
    await tester.pumpWidget(const OmletReborn());

    expect(find.byType(OmletReborn), findsOneWidget);
  });
}
