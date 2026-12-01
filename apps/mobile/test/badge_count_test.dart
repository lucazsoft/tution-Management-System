import 'package:flutter_test/flutter_test.dart';
import 'package:tms_mobile/shared/widgets/badge_count.dart';

void main() {
  test('badge label shows the number up to 9 and 9+ above', () {
    expect(badgeCountLabel(1), '1');
    expect(badgeCountLabel(9), '9');
    expect(badgeCountLabel(10), '9+');
    expect(badgeCountLabel(250), '9+');
  });
}
