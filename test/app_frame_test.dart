import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/app_scroll_behavior.dart';
import 'package:winnerlife/widgets/app_frame.dart';

void main() {
  testWidgets('téléphone : le contenu occupe toute la largeur', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: AppFrame(child: SizedBox.expand(key: Key('contenu'))),
      ),
    );

    final size = tester.getSize(find.byKey(const Key('contenu')));
    expect(size.width, 390);
    expect(size.height, 844);
  });

  testWidgets('PC : le contenu est centré et limité à 640 px', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: AppFrame(
          child: ColoredBox(key: Key('contenu'), color: Colors.black),
        ),
      ),
    );

    final rect = tester.getRect(find.byKey(const Key('contenu')));
    expect(rect.width, kAppFrameMaxWidth);
    expect(rect.left, (1400 - kAppFrameMaxWidth) / 2);
    expect(rect.height, 900);
  });

  testWidgets('tablette : le contenu est centré', (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: AppFrame(
          child: ColoredBox(key: Key('contenu'), color: Colors.black),
        ),
      ),
    );

    final rect = tester.getRect(find.byKey(const Key('contenu')));
    expect(rect.width, kAppFrameMaxWidth);
    expect(rect.left, (800 - kAppFrameMaxWidth) / 2);
  });

  test('PC : la souris et le pavé tactile font défiler les listes', () {
    const behavior = WinnerLifeScrollBehavior();
    expect(behavior.dragDevices, contains(PointerDeviceKind.mouse));
    expect(behavior.dragDevices, contains(PointerDeviceKind.trackpad));
    expect(behavior.dragDevices, contains(PointerDeviceKind.touch));
  });
}
