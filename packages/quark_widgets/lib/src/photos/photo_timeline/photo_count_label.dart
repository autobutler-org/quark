/// How many photos a year or a month holds, as a zoomed-out timeline words
/// it: "1 photo", "12,480 photos".
String photoCountLabel(int count) {
  final digits = count.toString();
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(',');
    grouped.write(digits[i]);
  }
  return count == 1 ? '1 photo' : '$grouped photos';
}
