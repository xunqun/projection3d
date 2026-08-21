import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:projection3d/main.dart';

void main() {
  testWidgets('App launches and switches between 3D and 2D mode', (WidgetTester tester) async {
    await tester.pumpWidget(const Projection3dDemoApp());
    await tester.pumpAndSettle();

    // Verify 2D TopDown title & Segmented buttons are present
    expect(find.text('2D 俯視地圖'), findsOneWidget);
    expect(find.text('3D 透視視角'), findsOneWidget);
    expect(find.text('Zoom 等級：'), findsOneWidget);

    // Switch to 3D mode
    await tester.tap(find.text('3D 透視視角'));
    await tester.pumpAndSettle();

    expect(find.text('點擊次數：0'), findsOneWidget);

    // Tap increment
    await tester.tap(find.byIcon(Icons.touch_app));
    await tester.pumpAndSettle();

    expect(find.text('點擊次數：1'), findsOneWidget);
  });
}
