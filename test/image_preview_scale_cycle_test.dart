import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:photo_view/photo_view.dart';

void main() {
  test('双击在整图与原尺寸间交替，不经过铺满档', () {
    var state = PhotoViewScaleState.initial;
    for (var step = 1; step <= 10; step++) {
      state = nextDoubleTapScaleState(state);
      expect(
        state,
        step.isOdd
            ? PhotoViewScaleState.originalSize
            : PhotoViewScaleState.initial,
        reason: '第 $step 次双击',
      );
    }
  });

  test('捏合缩放后的中间态双击一律收回整图', () {
    for (final state in const [
      PhotoViewScaleState.zoomedIn,
      PhotoViewScaleState.zoomedOut,
      PhotoViewScaleState.covering,
    ]) {
      expect(nextDoubleTapScaleState(state), PhotoViewScaleState.initial);
    }
  });
}
