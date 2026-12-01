/// Text for a count badge: the number itself up to 9, then "9+".
String badgeCountLabel(int count) => count > 9 ? '9+' : '$count';
