import 'dart:io';

/// Best guess at the device's LAN IPv4 address (Wi-Fi preferred; never loopback / cellular / VPN).
Future<String?> findLanAddress() async {
  final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
  final bad = RegExp(r'rmnet|ccmni|pdp|tun|ppp|veth|docker|vethernet|vmnet|vbox|utun|bridge|lo\b|loopback|bluetooth|teredo|isatap|pseudo', caseSensitive: false);
  final good = RegExp(r'wlan|wi-?fi|en0|ap0|swlan|wireless', caseSensitive: false);

  int score(NetworkInterface n, InternetAddress a) {
    var s = 0;
    final ip = a.address;
    if (a.isLinkLocal || ip.startsWith('169.254.')) return -100;
    if (ip.startsWith('192.168.') || ip.startsWith('10.') || RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) s += 10;
    if (good.hasMatch(n.name)) s += 20;
    if (bad.hasMatch(n.name)) s -= 50;
    if (n.name.toLowerCase().startsWith('eth') || n.name.toLowerCase().startsWith('ethernet')) s += 5;
    return s;
  }

  String? best;
  var bestScore = -1000;
  for (final n in ifs) {
    for (final a in n.addresses) {
      final sc = score(n, a);
      if (sc > bestScore) {
        bestScore = sc;
        best = a.address;
      }
    }
  }
  return bestScore < -40 ? null : best;
}

/// First free TCP port >= [start].
Future<int> findFreePort(int start) async {
  for (var p = start; p < start + 100; p++) {
    try {
      final s = await ServerSocket.bind(InternetAddress.anyIPv4, p);
      await s.close();
      return p;
    } catch (_) {}
  }
  return start;
}
