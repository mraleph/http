import 'dart:io';

void main() {
  final lines = File('input.txt').readAsLinesSync();
  final re = RegExp(r'^\s*(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(.*)$');
  final total = {};
  for (var match
      in lines.map((e) => re.firstMatch(e)).whereType<RegExpMatch>()) {
    final size = int.parse(match[3]!.substring(2), radix: 16);
    final what = match[6]!;
    total[what] = (total[what] ?? 0) + size;
  }
  print(total);
}
