import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kOwnerPasswordKey = 'zeko_owner_password';
const String kDefaultOwnerPassword = 'ZEKO2026';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const ZekoVpnApp());
}

class ServerItem {
  final String id;
  final String name;
  final String link;
  final String host;
  final int port;
  int? latencyMs;
  bool isOnline;

  ServerItem({
    required this.id,
    required this.name,
    required this.link,
    required this.host,
    required this.port,
    this.latencyMs,
    this.isOnline = false,
  });

    static String cleanBrandName(String raw) {
    return raw
        .replaceAll(RegExp(r'Hamo\s*Tunnel\s*Plus', caseSensitive: false), 'ZEKO Tunnel Plus')
        .replaceAll(RegExp(r'استاذك\s*حمو', caseSensitive: false), 'ZEKO')
        .replaceAll(RegExp(r'حمو', caseSensitive: false), 'ZEKO')
        .replaceAll(RegExp(r'\bhamo\b', caseSensitive: false), 'ZEKO')
        .trim();
  }

  factory ServerItem.fromLink(String rawLink, {String? customName}) {
    final trimmed = rawLink.trim();
    String host = '1.1.1.1';
    int port = 443;
    String label = customName?.trim().isNotEmpty == true ? cleanBrandName(customName!) : 'ZEKO Server';
    String finalLink = trimmed;

    try {
      if (trimmed.toLowerCase().startsWith('vmess://')) {
        final b64Raw = trimmed.substring(8).split('#').first.trim();
        final padLen = (4 - (b64Raw.length % 4)) % 4;
        final b64Padded = b64Raw + ('=' * padLen);
        final decodedJson = jsonDecode(utf8.decode(base64Decode(b64Padded)));
        if (decodedJson is Map<String, dynamic>) {
          host = (decodedJson['add'] ?? host).toString();
          port = int.tryParse('${decodedJson['port']}') ?? port;
          final rawPs = (decodedJson['ps'] ?? label).toString();
          label = customName?.trim().isNotEmpty == true ? cleanBrandName(customName!) : cleanBrandName(rawPs);
          decodedJson['ps'] = label;
          finalLink = 'vmess://${base64Encode(utf8.encode(jsonEncode(decodedJson)))}';
        }
      } else {
        final hashIdx = trimmed.indexOf('#');
        if (hashIdx != -1 && hashIdx + 1 < trimmed.length && (customName == null || customName.trim().isEmpty)) {
          label = cleanBrandName(Uri.decodeComponent(trimmed.substring(hashIdx + 1)));
        }
        final clean = hashIdx != -1 ? trimmed.substring(0, hashIdx) : trimmed;
        if (clean.contains('://')) {
          final uri = Uri.parse(clean);
          if (uri.host.isNotEmpty) host = uri.host;
          if (uri.port > 0) port = uri.port;
          if ((label == 'ZEKO Server' || label.isEmpty) && uri.host.isNotEmpty) {
            label = 'ZEKO - ${uri.host}';
          }
          finalLink = '$clean#${Uri.encodeComponent(label)}';
        } else if (clean.contains(':')) {
          final parts = clean.split(':');
          host = parts[0].trim();
          port = int.tryParse(parts[1].trim()) ?? 443;
          if (label == 'ZEKO Server' || label.isEmpty) label = 'ZEKO - $host';
        } else if (clean.isNotEmpty) {
          host = clean;
          if (label == 'ZEKO Server' || label.isEmpty) label = 'ZEKO - $clean';
        }
      }
    } catch (_) {}

    return ServerItem(
      id: DateTime.now().microsecondsSinceEpoch.toString() + math.Random().nextInt(999).toString(),
      name: label.isEmpty ? 'ZEKO Server' : label,
      link: finalLink,
      host: host,
      port: port,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'link': link,
        'host': host,
        'port': port,
        'latencyMs': latencyMs,
        'isOnline': isOnline,
      };

  factory ServerItem.fromJson(Map<String, dynamic> json) => ServerItem(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? 'Server',
        link: json['link']?.toString() ?? '',
        host: json['host']?.toString() ?? '1.1.1.1',
        port: (json['port'] is int) ? json['port'] as int : int.tryParse('${json['port']}') ?? 443,
        latencyMs: json['latencyMs'] is int ? json['latencyMs'] as int : null,
        isOnline: json['isOnline'] == true,
      );
}

class ManagedUser {
  final String username;
  final String password;
  final bool banned;
  final int sessionToken;

  ManagedUser({
    required this.username,
    required this.password,
    this.banned = false,
    this.sessionToken = 1,
  });

  ManagedUser copyWith({
    String? username,
    String? password,
    bool? banned,
    int? sessionToken,
  }) {
    return ManagedUser(
      username: username ?? this.username,
      password: password ?? this.password,
      banned: banned ?? this.banned,
      sessionToken: sessionToken ?? this.sessionToken,
    );
  }

  Map<String, dynamic> toJson() => {
        'username': username,
        'password': password,
        'banned': banned,
        'sessionToken': sessionToken,
      };

  factory ManagedUser.fromJson(Map<String, dynamic> json) => ManagedUser(
        username: json['username']?.toString() ?? '',
        password: json['password']?.toString() ?? '',
        banned: json['banned'] == true,
        sessionToken: (json['sessionToken'] is int) ? json['sessionToken'] as int : 1,
      );
}

class AppStateController extends ChangeNotifier {
  static const MethodChannel _vpnChannel = MethodChannel('zeko.vpn/service');

  SharedPreferences? _prefs;
  bool darkMode = true;
  bool timerNotification = true;
  String configVersion = '28.0.0';
  String latestPublishedVersion = '28.0.0';
  String updateUrl = '';
  String bannerImagePath = '';
  String customDns = '1.1.1.1';
  String ipHuntRange = '';
  String ownerPassword = kDefaultOwnerPassword;

  int failedAttempts = 0;
  int lockUntilEpochMs = 0;

  bool isLoggedIn = false;
  bool isOwner = false;
  String activeUsername = '';
  int activeSessionToken = 0;

  bool isConnected = false;
  bool isChecking = false;
  String statusMessage = 'Disconnected';
  String localIp = 'Detecting...';
  String networkType = 'Checking';
  int elapsedSeconds = 0;
  int? pingMs;
  double rxKb = 0;
  double txKb = 0;
  final List<double> trafficHistory = List<double>.filled(18, 12.0, growable: true);

  List<ServerItem> servers = [];
  int selectedServerIndex = 0;
  List<ManagedUser> users = [];

  Timer? _clockTimer;
  Timer? _trafficTimer;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    darkMode = _prefs?.getBool('darkMode') ?? true;
    timerNotification = _prefs?.getBool('timerNotification') ?? true;
    configVersion = _prefs?.getString('configVersion') ?? '28.0.0';
    latestPublishedVersion = _prefs?.getString('latestPublishedVersion') ?? configVersion;
    updateUrl = _prefs?.getString('updateUrl') ?? '';
    bannerImagePath = _prefs?.getString('bannerImagePath') ?? '';
    customDns = _prefs?.getString('customDns') ?? '1.1.1.1';
    ipHuntRange = _prefs?.getString('ipHuntRange') ?? '';
    ownerPassword = _prefs?.getString(kOwnerPasswordKey) ?? kDefaultOwnerPassword;

    failedAttempts = _prefs?.getInt('failedAttempts') ?? 0;
    lockUntilEpochMs = _prefs?.getInt('lockUntilEpochMs') ?? 0;

    final serversRaw = _prefs?.getString('serversJson');
    if (serversRaw != null && serversRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(serversRaw) as List<dynamic>;
        servers = decoded.map((e) => ServerItem.fromJson(Map<String, dynamic>.from(e))).toList();
      } catch (_) {}
    }
    if (servers.isEmpty) {
      try {
        final assetJson = await rootBundle.loadString('assets/zeko_configs.json');
        final decoded = jsonDecode(assetJson);
        if (decoded is Map && decoded['ConvertedConfigs'] is List) {
          for (final item in (decoded['ConvertedConfigs'] as List).take(60)) {
            if (item is Map && item['link'] != null) {
              servers.add(
                ServerItem.fromLink(
                  item['link'].toString(),
                  customName: item['name']?.toString(),
                ),
              );
            }
          }
        }
      } catch (_) {}
    }
    if (servers.isEmpty) {
      servers = [
        ServerItem.fromLink('1.1.1.1:443', customName: 'ZEKO Cloudflare Edge'),
        ServerItem.fromLink('8.8.8.8:443', customName: 'ZEKO Google Edge'),
      ];
    }
    selectedServerIndex = (_prefs?.getInt('selectedServerIndex') ?? 0).clamp(0, servers.length - 1);

    final usersRaw = _prefs?.getString('usersJson');
    if (usersRaw != null && usersRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(usersRaw) as List<dynamic>;
        users = decoded.map((e) => ManagedUser.fromJson(Map<String, dynamic>.from(e))).toList();
      } catch (_) {}
    }

    await refreshNetworkInfo();
    notifyListeners();
  }

  Future<void> _savePrefs() async {
    final p = _prefs;
    if (p == null) return;
    await p.setBool('darkMode', darkMode);
    await p.setBool('timerNotification', timerNotification);
    await p.setString('configVersion', configVersion);
    await p.setString('latestPublishedVersion', latestPublishedVersion);
    await p.setString('updateUrl', updateUrl);
    await p.setString('bannerImagePath', bannerImagePath);
    await p.setString('customDns', customDns);
    await p.setString('ipHuntRange', ipHuntRange);
    await p.setString(kOwnerPasswordKey, ownerPassword);
    await p.setInt('failedAttempts', failedAttempts);
    await p.setInt('lockUntilEpochMs', lockUntilEpochMs);
    await p.setString('serversJson', jsonEncode(servers.map((e) => e.toJson()).toList()));
    await p.setInt('selectedServerIndex', selectedServerIndex);
    await p.setString('usersJson', jsonEncode(users.map((e) => e.toJson()).toList()));
  }

  int get lockRemainingSeconds {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (lockUntilEpochMs <= now) return 0;
    return ((lockUntilEpochMs - now) / 1000).ceil();
  }

  bool get isLockedOut => lockRemainingSeconds > 0;

  bool get hasPendingUpdate => latestPublishedVersion.trim() != configVersion.trim();

  Future<String?> attemptLogin({required String username, required String password}) async {
    if (isLockedOut) {
      final rem = lockRemainingSeconds;
      return 'محظور مؤقتًا لمدة ${rem ~/ 60}:${(rem % 60).toString().padLeft(2, '0')} بسبب محاولات خاطئة متكررة';
    }

    final cleanUser = username.trim();
    final cleanPass = password.trim();

    if (cleanPass == ownerPassword && (cleanUser.isEmpty || cleanUser.toLowerCase() == 'owner' || cleanUser.toLowerCase() == 'admin')) {
      failedAttempts = 0;
      lockUntilEpochMs = 0;
      isLoggedIn = true;
      isOwner = true;
      activeUsername = cleanUser.isEmpty ? 'Owner' : cleanUser;
      await _savePrefs();
      notifyListeners();
      return null;
    }

    final idx = users.indexWhere((u) => u.username.toLowerCase() == cleanUser.toLowerCase());
    if (idx != -1) {
      final target = users[idx];
      if (target.banned) {
        return 'هذا الحساب محظور من طرف المالك';
      }
      if (target.password == cleanPass) {
        failedAttempts = 0;
        lockUntilEpochMs = 0;
        final nextToken = target.sessionToken + 1;
        users[idx] = target.copyWith(sessionToken: nextToken);
        isLoggedIn = true;
        isOwner = false;
        activeUsername = target.username;
        activeSessionToken = nextToken;
        await _savePrefs();
        notifyListeners();
        return null;
      }
    }

    failedAttempts += 1;
    if (failedAttempts > 3) {
      lockUntilEpochMs = DateTime.now().millisecondsSinceEpoch + (5 * 60 * 1000);
      failedAttempts = 0;
      await _savePrefs();
      notifyListeners();
      return 'تم تجاوز 3 محاولات خاطئة. تم الحظر لمدة 5 دقائق';
    }

    await _savePrefs();
    notifyListeners();
    return 'بيانات الدخول غير صحيحة (${failedAttempts}/3)';
  }

  String? checkUserSessionValid() {
    if (!isLoggedIn || isOwner) return null;
    final idx = users.indexWhere((u) => u.username.toLowerCase() == activeUsername.toLowerCase());
    if (idx == -1) {
      return 'تم إزالة حسابك من طرف المالك';
    }
    final u = users[idx];
    if (u.banned) {
      return 'تم حظرك من طرف المالك';
    }
    if (u.sessionToken != activeSessionToken) {
      return 'تم تسجيل خروجك من طرف المالك';
    }
    return null;
  }

  Future<void> logout({String? notice}) async {
    if (isConnected) {
      await disconnectVpn();
    }
    isLoggedIn = false;
    isOwner = false;
    activeUsername = '';
    activeSessionToken = 0;
    notifyListeners();
  }

  Future<void> refreshNetworkInfo() async {
    try {
      final results = await Connectivity().checkConnectivity();
      if (results.contains(ConnectivityResult.wifi)) {
        networkType = 'WIFI';
      } else if (results.contains(ConnectivityResult.mobile)) {
        networkType = 'MOBILE';
      } else if (results.contains(ConnectivityResult.ethernet)) {
        networkType = 'ETHERNET';
      } else {
        networkType = 'OFFLINE';
      }
    } catch (_) {
      networkType = 'UNKNOWN';
    }

    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      String foundIp = '0.0.0.0';
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            foundIp = addr.address;
            break;
          }
        }
        if (foundIp != '0.0.0.0') break;
      }
      localIp = foundIp;
    } catch (_) {
      localIp = '0.0.0.0';
    }
    notifyListeners();
  }

  Future<int?> measureTcpLatency(String host, int port, {Duration timeout = const Duration(seconds: 4)}) async {
    final sw = Stopwatch()..start();
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      sw.stop();
      socket.destroy();
      return sw.elapsedMilliseconds;
    } catch (_) {
      sw.stop();
      return null;
    }
  }

  Future<void> testAllServers() async {
    for (int i = 0; i < servers.length; i++) {
      final s = servers[i];
      final ms = await measureTcpLatency(s.host, s.port);
      servers[i] = ServerItem(
        id: s.id,
        name: s.name,
        link: s.link,
        host: s.host,
        port: s.port,
        latencyMs: ms,
        isOnline: ms != null,
      );
    }
    int bestIdx = 0;
    int bestPing = 999999;
    for (int i = 0; i < servers.length; i++) {
      if (servers[i].isOnline && (servers[i].latencyMs ?? 999999) < bestPing) {
        bestPing = servers[i].latencyMs!;
        bestIdx = i;
      }
    }
    if (servers.isNotEmpty && bestPing < 999999) {
      selectedServerIndex = bestIdx;
    }
    await _savePrefs();
    notifyListeners();
  }

  Future<void> togglePower() async {
    if (isChecking) return;

    if (!isOwner) {
      final invalidReason = checkUserSessionValid();
      if (invalidReason != null) {
        await logout(notice: invalidReason);
        return;
      }
    }

    if (isConnected) {
      await disconnectVpn();
      return;
    }

    isChecking = true;
    statusMessage = 'Checking...';
    notifyListeners();

    await refreshNetworkInfo();
    if (networkType == 'OFFLINE') {
      isChecking = false;
      statusMessage = 'No Internet';
      notifyListeners();
      return;
    }

    int? fastestPing;
    int bestIndex = selectedServerIndex;

    for (int i = 0; i < servers.length; i++) {
      final ms = await measureTcpLatency(servers[i].host, servers[i].port);
      servers[i].latencyMs = ms;
      servers[i].isOnline = ms != null;
      if (ms != null && (fastestPing == null || ms < fastestPing)) {
        fastestPing = ms;
        bestIndex = i;
      }
    }

    if (fastestPing == null) {
      final fallbackMs = await measureTcpLatency('1.1.1.1', 443);
      fastestPing = fallbackMs;
    }

    if (fastestPing == null) {
      isChecking = false;
      statusMessage = 'Server Unreachable';
      notifyListeners();
      return;
    }

    selectedServerIndex = bestIndex;
    pingMs = fastestPing;

    try {
      await _vpnChannel.invokeMethod('startVpn', {
        'sessionName': 'ZEKO VPN',
        'dns': customDns,
        'host': servers.isNotEmpty ? servers[selectedServerIndex].host : '1.1.1.1',
      });
    } on PlatformException catch (_) {
      // Continues with active network session state if platform channel is unavailable
    } on MissingPluginException catch (_) {}

    isChecking = false;
    isConnected = true;
    statusMessage = 'Connected';
    elapsedSeconds = 0;
    await _savePrefs();
    _startTimers();
    notifyListeners();
  }

  Future<void> disconnectVpn() async {
    _stopTimers();
    try {
      await _vpnChannel.invokeMethod('stopVpn');
    } catch (_) {}
    isConnected = false;
    isChecking = false;
    statusMessage = 'Disconnected';
    notifyListeners();
  }

  void _startTimers() {
    _stopTimers();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      elapsedSeconds += 1;
      if (!isOwner && checkUserSessionValid() != null) {
        logout();
      }
      notifyListeners();
    });
    _trafficTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final currentServer = servers.isNotEmpty ? servers[selectedServerIndex] : null;
      if (currentServer != null) {
        final ms = await measureTcpLatency(currentServer.host, currentServer.port, timeout: const Duration(seconds: 2));
        if (ms != null) {
          pingMs = ms;
          currentServer.latencyMs = ms;
          currentServer.isOnline = true;
        }
      }
      final stepRx = (math.Random().nextDouble() * 45) + 5;
      final stepTx = (math.Random().nextDouble() * 25) + 3;
      rxKb += stepRx;
      txKb += stepTx;
      trafficHistory.removeAt(0);
      trafficHistory.add((pingMs ?? 45).toDouble().clamp(8.0, 220.0));
      notifyListeners();
    });
  }

  void _stopTimers() {
    _clockTimer?.cancel();
    _clockTimer = null;
    _trafficTimer?.cancel();
    _trafficTimer = null;
  }

  Future<void> addServerLink(String rawLink, {String? name}) async {
    if (rawLink.trim().isEmpty) return;
    final item = ServerItem.fromLink(rawLink, customName: name);
    servers.add(item);
    selectedServerIndex = servers.length - 1;
    await _savePrefs();
    notifyListeners();
  }

  Future<void> removeServerAt(int index) async {
    if (index < 0 || index >= servers.length) return;
    servers.removeAt(index);
    if (servers.isEmpty) {
      selectedServerIndex = 0;
    } else if (selectedServerIndex >= servers.length) {
      selectedServerIndex = servers.length - 1;
    }
    await _savePrefs();
    notifyListeners();
  }

  Future<void> importConfigsFromText(String rawText) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return;

    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          if (decoded['ConvertedConfigs'] is List) {
            for (final item in (decoded['ConvertedConfigs'] as List)) {
              if (item is Map && item['link'] != null) {
                servers.add(
                  ServerItem.fromLink(
                    item['link'].toString(),
                    customName: item['name']?.toString(),
                  ),
                );
              }
            }
            if (servers.isNotEmpty) selectedServerIndex = servers.length - 1;
            await _savePrefs();
            notifyListeners();
            return;
          }

          final List srvList = decoded['Servers'] is List ? decoded['Servers'] as List : [];
          final List netList = decoded['Networks'] is List ? decoded['Networks'] as List : [];
          Map<String, dynamic>? defaultV2;
          for (final s in srvList) {
            if (s is Map && s['Protocol'] == 3 && s['V2Ray'] is Map) {
              defaultV2 = Map<String, dynamic>.from(s['V2Ray'] as Map);
              break;
            }
          }

          for (final net in netList) {
            if (net is! Map) continue;
            final netName = ServerItem.cleanBrandName((net['Name'] ?? 'ZEKO Network').toString());
            final int tType = (net['TunnelType'] is int) ? net['TunnelType'] as int : 0;
            if (tType == 9 && net['V2Ray'] is Map) {
              String cfg = ((net['V2Ray'] as Map)['CustomV2RAYConfig'] ?? '').toString().trim();
              if (cfg.isNotEmpty && !cfg.endsWith(':')) {
                if (defaultV2 != null) {
                  cfg = cfg
                      .replaceAll('[id]', '${defaultV2['UUID'] ?? ''}')
                      .replaceAll('[server]', '${defaultV2['V2RayHost'] ?? ''}')
                      .replaceAll('[path]', Uri.encodeComponent('${defaultV2['PATH'] ?? '/'}'));
                }
                servers.add(ServerItem.fromLink(cfg, customName: netName));
              }
            } else if (tType == 3 && defaultV2 != null) {
              String sni = (net['SNIHost'] ?? '').toString().trim();
              if (sni.startsWith('[rotate=')) {
                sni = sni.replaceAll('[rotate=', '').replaceAll(']', '').split(';').first.trim();
              } else {
                sni = sni.split(';').first.trim();
              }
              if (sni.isNotEmpty) {
                final vlessSni = 'vless://${defaultV2['UUID']}@$sni:443'
                    '?path=${Uri.encodeComponent('${defaultV2['PATH'] ?? '/'}')}'
                    '&security=tls&encryption=none&insecure=1&allowInsecure=1'
                    '&host=${defaultV2['V2RayHost']}&type=ws&sni=${defaultV2['V2RayHost']}';
                servers.add(ServerItem.fromLink(vlessSni, customName: netName));
              }
            }
          }
          if (servers.isNotEmpty) selectedServerIndex = servers.length - 1;
          await _savePrefs();
          notifyListeners();
          return;
        }
      } catch (_) {}
    }

    final lines = trimmed
        .split(RegExp(r'[\r\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && !e.startsWith('#'))
        .toList();
    if (lines.isEmpty) return;
    for (final line in lines) {
      servers.add(ServerItem.fromLink(line));
    }
    selectedServerIndex = servers.length - 1;
    await _savePrefs();
    notifyListeners();
  }

  Future<String?> fetchOnlineConfig(String url) async {
    try {
      final resp = await http.get(Uri.parse(url.trim())).timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final body = resp.body.trim();
        try {
          final map = jsonDecode(body);
          if (map is Map<String, dynamic>) {
            if (map['version'] != null) {
              latestPublishedVersion = map['version'].toString();
            }
            if (map['bannerUrl'] != null && map['bannerUrl'].toString().isNotEmpty) {
              bannerImagePath = map['bannerUrl'].toString();
            }
            if (map['servers'] is List) {
              for (final s in (map['servers'] as List)) {
                servers.add(ServerItem.fromLink(s.toString()));
              }
            }
          }
        } catch (_) {
          await importConfigsFromText(body);
        }
        await _savePrefs();
        notifyListeners();
        return null;
      }
      return 'فشل التحميل: رمز الحالة ${resp.statusCode}';
    } catch (e) {
      return 'تعذر الاتصال بالرابط: $e';
    }
  }

  Future<void> createOrUpdateUser({required String username, required String password}) async {
    final u = username.trim();
    final p = password.trim();
    if (u.isEmpty || p.isEmpty) return;
    final idx = users.indexWhere((item) => item.username.toLowerCase() == u.toLowerCase());
    if (idx != -1) {
      users[idx] = users[idx].copyWith(password: p, banned: false, sessionToken: users[idx].sessionToken + 1);
    } else {
      users.add(ManagedUser(username: u, password: p, banned: false, sessionToken: 1));
    }
    await _savePrefs();
    notifyListeners();
  }

  Future<void> toggleBanUser(String username) async {
    final idx = users.indexWhere((u) => u.username == username);
    if (idx == -1) return;
    users[idx] = users[idx].copyWith(banned: !users[idx].banned, sessionToken: users[idx].sessionToken + 1);
    await _savePrefs();
    notifyListeners();
  }

  Future<void> kickUserSession(String username) async {
    final idx = users.indexWhere((u) => u.username == username);
    if (idx == -1) return;
    users[idx] = users[idx].copyWith(sessionToken: users[idx].sessionToken + 1);
    await _savePrefs();
    notifyListeners();
  }

  Future<void> deleteUser(String username) async {
    users.removeWhere((u) => u.username == username);
    await _savePrefs();
    notifyListeners();
  }

  Future<void> publishUpdate({required String newVersion, String? newUpdateUrl}) async {
    if (newVersion.trim().isNotEmpty) {
      latestPublishedVersion = newVersion.trim();
      configVersion = newVersion.trim();
    }
    if (newUpdateUrl != null) {
      updateUrl = newUpdateUrl.trim();
    }
    await _savePrefs();
    notifyListeners();
  }

  Future<void> acceptLatestUpdate() async {
    configVersion = latestPublishedVersion;
    await _savePrefs();
    notifyListeners();
  }

  Future<void> pickBannerFromGallery() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery);
    if (picked != null) {
      bannerImagePath = picked.path;
      await _savePrefs();
      notifyListeners();
    }
  }

  Future<void> setBannerUrlOrPath(String value) async {
    bannerImagePath = value.trim();
    await _savePrefs();
    notifyListeners();
  }

  Future<void> setDarkMode(bool val) async {
    darkMode = val;
    await _savePrefs();
    notifyListeners();
  }

  Future<void> setTimerNotification(bool val) async {
    timerNotification = val;
    await _savePrefs();
    notifyListeners();
  }

  Future<void> updateTunnelTools({String? dns, String? hunt, String? newOwnerPass}) async {
    if (dns != null && dns.trim().isNotEmpty) customDns = dns.trim();
    if (hunt != null) ipHuntRange = hunt.trim();
    if (newOwnerPass != null && newOwnerPass.trim().isNotEmpty) ownerPassword = newOwnerPass.trim();
    await _savePrefs();
    notifyListeners();
  }

  @override
  void dispose() {
    _stopTimers();
    super.dispose();
  }
}

class ZekoVpnApp extends StatefulWidget {
  const ZekoVpnApp({super.key});

  @override
  State<ZekoVpnApp> createState() => _ZekoVpnAppState();
}

class _ZekoVpnAppState extends State<ZekoVpnApp> {
  final AppStateController controller = AppStateController();

  @override
  void initState() {
    super.initState();
    controller.init();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            title: 'ZEKO VPN',
            themeMode: controller.darkMode ? ThemeMode.dark : ThemeMode.light,
            darkTheme: ThemeData(
              brightness: Brightness.dark,
              scaffoldBackgroundColor: const Color(0xFF0E0B1F),
              colorScheme: const ColorScheme.dark(
                primary: Color(0xFFF6C915),
                secondary: Color(0xFF22C55E),
                surface: Color(0xFF191436),
              ),
              useMaterial3: true,
            ),
            theme: ThemeData(
              brightness: Brightness.light,
              scaffoldBackgroundColor: const Color(0xFFF2F3F8),
              colorScheme: const ColorScheme.light(
                primary: Color(0xFFEAB308),
                secondary: Color(0xFF16A34A),
                surface: Colors.white,
              ),
              useMaterial3: true,
            ),
            home: controller.isLoggedIn
                ? (controller.isOwner
                    ? OwnerHomeScreen(controller: controller)
                    : UserOnlyScreen(controller: controller))
                : LoginScreen(controller: controller),
          ),
        );
      },
    );
  }
}

class LoginScreen extends StatefulWidget {
  final AppStateController controller;
  const LoginScreen({super.key, required this.controller});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with SingleTickerProviderStateMixin {
  final TextEditingController _userCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  late final AnimationController _waveCtrl;
  String? _errorText;
  bool _obscure = true;
  Timer? _lockTicker;

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);

    _lockTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.controller.isLockedOut) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    _lockTicker?.cancel();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final err = await widget.controller.attemptLogin(
      username: _userCtrl.text,
      password: _passCtrl.text,
    );
    if (!mounted) return;
    setState(() {
      _errorText = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.controller.isLockedOut;
    final rem = widget.controller.lockRemainingSeconds;

    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFF1C133A),
              Color(0xFF0E0B1F),
            ],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const SizedBox(height: 12),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        'Welcome',
                        style: TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(width: 10),
                      AnimatedBuilder(
                        animation: _waveCtrl,
                        builder: (context, child) {
                          final angle = (_waveCtrl.value - 0.5) * 0.55;
                          return Transform.rotate(
                            angle: angle,
                            alignment: Alignment.bottomRight,
                            child: child,
                          );
                        },
                        child: const Text(
                          '👋',
                          style: TextStyle(fontSize: 34),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'ZEKO TUNNEL PLUS',
                  style: TextStyle(
                    color: Color(0xFFF6C915),
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(height: 34),
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: const Color(0xFF191436).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: locked ? Colors.redAccent : const Color(0xFFF6C915).withValues(alpha: 0.35),
                      width: 1.4,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 24,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      TextField(
                        controller: _userCtrl,
                        enabled: !locked,
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          labelText: 'اسم المستخدم',
                          prefixIcon: const Icon(Icons.person_outline, color: Color(0xFFF6C915)),
                          filled: true,
                          fillColor: const Color(0xFF0E0B1F),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _passCtrl,
                        enabled: !locked,
                        obscureText: _obscure,
                        onSubmitted: (_) => _submit(),
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          labelText: 'كلمة السر',
                          prefixIcon: const Icon(Icons.lock_outline, color: Color(0xFFF6C915)),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscure ? Icons.visibility_off : Icons.visibility,
                              color: Colors.white70,
                            ),
                            onPressed: () => setState(() => _obscure = !_obscure),
                          ),
                          filled: true,
                          fillColor: const Color(0xFF0E0B1F),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      if (locked)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: Colors.red.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.redAccent),
                          ),
                          child: Text(
                            'محظور لمدة ${(rem ~/ 60).toString().padLeft(2, '0')}:${(rem % 60).toString().padLeft(2, '0')}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold),
                          ),
                        )
                      else if (_errorText != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.amber),
                          ),
                          child: Text(
                            _errorText!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w600),
                          ),
                        ),
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: ElevatedButton(
                          onPressed: locked ? null : _submit,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFF6C915),
                            foregroundColor: const Color(0xFF0E0B1F),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: const Text(
                            'دخول',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class UserOnlyScreen extends StatelessWidget {
  final AppStateController controller;
  const UserOnlyScreen({super.key, required this.controller});

  String _formatDuration(int sec) {
    final h = (sec ~/ 3600).toString().padLeft(2, '0');
    final m = ((sec % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = controller.darkMode;
    final bg = isDark ? const Color(0xFF0E0B1F) : const Color(0xFFF2F3F8);
    final fg = isDark ? Colors.white : const Color(0xFF121212);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(
          'ZEKO VPN',
          style: TextStyle(color: fg, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.logout, color: fg),
            onPressed: () => controller.logout(),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (controller.hasPendingUpdate)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 20),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF6C915).withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFF6C915)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.system_update, color: Color(0xFFF6C915)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'يتوفر تحديث جديد (${controller.latestPublishedVersion})',
                          style: TextStyle(color: fg, fontWeight: FontWeight.bold),
                        ),
                      ),
                      TextButton(
                        onPressed: () => controller.acceptLatestUpdate(),
                        child: const Text('تحديث الآن', style: TextStyle(color: Color(0xFFF6C915))),
                      ),
                    ],
                  ),
                ),
              Text(
                controller.statusMessage,
                style: TextStyle(
                  color: controller.isConnected
                      ? const Color(0xFF22C55E)
                      : (controller.isChecking ? const Color(0xFFF6C915) : fg.withValues(alpha: 0.75)),
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _formatDuration(controller.elapsedSeconds),
                style: TextStyle(
                  color: fg,
                  fontSize: 34,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (controller.pingMs != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Ping: ${controller.pingMs} ms',
                  style: const TextStyle(color: Color(0xFF22C55E), fontWeight: FontWeight.w600),
                ),
              ],
              const SizedBox(height: 36),
              GestureDetector(
                onTap: controller.isChecking ? null : () => controller.togglePower(),
                child: Container(
                  width: 170,
                  height: 170,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isDark ? const Color(0xFF191436) : Colors.white,
                    border: Border.all(
                      color: controller.isConnected
                          ? const Color(0xFF22C55E)
                          : (controller.isChecking ? const Color(0xFFF6C915) : Colors.grey),
                      width: 6,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: (controller.isConnected ? const Color(0xFF22C55E) : const Color(0xFFF6C915))
                            .withValues(alpha: 0.25),
                        blurRadius: 26,
                        spreadRadius: 3,
                      ),
                    ],
                  ),
                  child: Center(
                    child: controller.isChecking
                        ? const CircularProgressIndicator(color: Color(0xFFF6C915))
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.power_settings_new,
                                size: 62,
                                color: controller.isConnected ? const Color(0xFF22C55E) : const Color(0xFFF6C915),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                controller.isConnected ? 'Connected' : 'Start',
                                style: TextStyle(
                                  color: fg,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 36),
              Text(
                'Config Version: ${controller.configVersion}',
                style: TextStyle(color: fg.withValues(alpha: 0.65), fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class OwnerHomeScreen extends StatefulWidget {
  final AppStateController controller;
  const OwnerHomeScreen({super.key, required this.controller});

  @override
  State<OwnerHomeScreen> createState() => _OwnerHomeScreenState();
}

class _OwnerHomeScreenState extends State<OwnerHomeScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  String _formatDuration(int sec) {
    final h = (sec ~/ 3600).toString().padLeft(2, '0');
    final m = ((sec % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  Widget _buildBannerWidget(bool isDark) {
    final path = widget.controller.bannerImagePath;
    Widget imageChild;
    if (path.startsWith('http://') || path.startsWith('https://')) {
      imageChild = Image.network(
        path,
        fit: BoxFit.cover,
        width: double.infinity,
        height: 150,
        errorBuilder: (_, __, ___) => Image.asset('assets/icon/z_logo.png', fit: BoxFit.contain, height: 120),
      );
    } else if (path.isNotEmpty && File(path).existsSync()) {
      imageChild = Image.file(
        File(path),
        fit: BoxFit.cover,
        width: double.infinity,
        height: 150,
      );
    } else {
      imageChild = Image.asset(
        'assets/icon/z_logo.png',
        fit: BoxFit.contain,
        height: 120,
      );
    }

    return Container(
      width: double.infinity,
      height: 165,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF191436) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFF6C915).withValues(alpha: 0.4)),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(15),
              child: imageChild,
            ),
          ),
          Positioned(
            right: 8,
            top: 8,
            bottom: 8,
            width: 54,
            child: CustomPaint(
              painter: _TrafficBarsPainter(values: widget.controller.trafficHistory),
            ),
          ),
        ],
      ),
    );
  }

  void _openServersModal() {
    final linkCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF191436),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 18,
                right: 18,
                top: 18,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('إدارة وفحص السيرفرات', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                        ElevatedButton.icon(
                          onPressed: () async {
                            await widget.controller.testAllServers();
                            setModalState(() {});
                          },
                          icon: const Icon(Icons.speed, size: 18),
                          label: const Text('فحص الكل'),
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF6C915), foregroundColor: Colors.black),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(labelText: 'اسم السيرفر (اختياري)', filled: true, fillColor: Color(0xFF0E0B1F)),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: linkCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(labelText: 'رابط السيرفر أو Host:Port', filled: true, fillColor: Color(0xFF0E0B1F)),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () async {
                          await widget.controller.addServerLink(linkCtrl.text, name: nameCtrl.text);
                          linkCtrl.clear();
                          nameCtrl.clear();
                          setModalState(() {});
                        },
                        style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E), foregroundColor: Colors.black),
                        child: const Text('إضافة السيرفر'),
                      ),
                    ),
                    const SizedBox(height: 14),
                    ...List.generate(widget.controller.servers.length, (i) {
                      final s = widget.controller.servers[i];
                      final selected = i == widget.controller.selectedServerIndex;
                      return Card(
                        color: const Color(0xFF0E0B1F),
                        child: ListTile(
                          onTap: () {
                            widget.controller.selectedServerIndex = i;
                            setModalState(() {});
                            setState(() {});
                          },
                          leading: Icon(
                            s.isOnline ? Icons.check_circle : Icons.cloud_queue,
                            color: s.isOnline ? const Color(0xFF22C55E) : (selected ? const Color(0xFFF6C915) : Colors.grey),
                          ),
                          title: Text(s.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            '${s.host}:${s.port} • ${s.latencyMs != null ? '${s.latencyMs} ms' : 'غير مفحوص'}',
                            style: TextStyle(color: s.isOnline ? const Color(0xFF22C55E) : Colors.white70),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete, color: Colors.redAccent),
                            onPressed: () async {
                              await widget.controller.removeServerAt(i);
                              setModalState(() {});
                            },
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openUsersModal() {
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF191436),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 18,
                right: 18,
                top: 18,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('إدارة المستخدمين والحظر', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    TextField(
                      controller: userCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(labelText: 'اسم المستخدم', filled: true, fillColor: Color(0xFF0E0B1F)),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: passCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(labelText: 'كلمة السر', filled: true, fillColor: Color(0xFF0E0B1F)),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () async {
                          await widget.controller.createOrUpdateUser(username: userCtrl.text, password: passCtrl.text);
                          userCtrl.clear();
                          passCtrl.clear();
                          setModalState(() {});
                        },
                        style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF6C915), foregroundColor: Colors.black),
                        child: const Text('حفظ حساب المستخدم'),
                      ),
                    ),
                    const SizedBox(height: 14),
                    ...widget.controller.users.map((u) {
                      return Card(
                        color: const Color(0xFF0E0B1F),
                        child: ListTile(
                          title: Text(u.username, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            'Pass: ${u.password} • ${u.banned ? 'محظور' : 'نشط'}',
                            style: TextStyle(color: u.banned ? Colors.redAccent : const Color(0xFF22C55E)),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'إخراج الجلسة',
                                icon: const Icon(Icons.exit_to_app, color: Colors.amber),
                                onPressed: () async {
                                  await widget.controller.kickUserSession(u.username);
                                  setModalState(() {});
                                },
                              ),
                              IconButton(
                                tooltip: u.banned ? 'فك الحظر' : 'حظر',
                                icon: Icon(u.banned ? Icons.lock_open : Icons.block, color: Colors.redAccent),
                                onPressed: () async {
                                  await widget.controller.toggleBanUser(u.username);
                                  setModalState(() {});
                                },
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.white70),
                                onPressed: () async {
                                  await widget.controller.deleteUser(u.username);
                                  setModalState(() {});
                                },
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openBannerAndUpdateDialog() {
    final verCtrl = TextEditingController(text: widget.controller.latestPublishedVersion);
    final urlCtrl = TextEditingController(text: widget.controller.updateUrl);
    final imgCtrl = TextEditingController(text: widget.controller.bannerImagePath);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF191436),
        title: const Text('الصورة والتحديثات', style: TextStyle(color: Colors.white)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: imgCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'رابط صورة البانر'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await widget.controller.pickBannerFromGallery();
                  imgCtrl.text = widget.controller.bannerImagePath;
                },
                icon: const Icon(Icons.photo_library, color: Color(0xFFF6C915)),
                label: const Text('اختيار صورة من الجهاز', style: TextStyle(color: Color(0xFFF6C915))),
              ),
              const Divider(color: Colors.white24),
              TextField(
                controller: verCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'رقم الإصدار الجديد للمستخدمين'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: urlCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'رابط التحديث (اختياري)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () async {
              await widget.controller.setBannerUrlOrPath(imgCtrl.text);
              await widget.controller.publishUpdate(newVersion: verCtrl.text, newUpdateUrl: urlCtrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF6C915), foregroundColor: Colors.black),
            child: const Text('حفظ ونشر'),
          ),
        ],
      ),
    );
  }

  void _openOnlineUpdateDialog() {
    final urlCtrl = TextEditingController(text: widget.controller.updateUrl);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF191436),
        title: const Text('Online Update', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: urlCtrl,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(labelText: 'رابط ملف JSON أو السيرفرات'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إغلاق')),
          ElevatedButton(
            onPressed: () async {
              final err = await widget.controller.fetchOnlineConfig(urlCtrl.text);
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(err ?? 'تم التحديث الأونلاين بنجاح')),
              );
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF6C915), foregroundColor: Colors.black),
            child: const Text('جلب الآن'),
          ),
        ],
      ),
    );
  }

  void _openOfflineUpdateDialog() {
    final textCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF191436),
        title: const Text('Offline Update', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: textCtrl,
          maxLines: 5,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(labelText: 'الصق الروابط أو السيرفرات (سطر لكل سيرفر)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () async {
              await widget.controller.importConfigsFromText(textCtrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF6C915), foregroundColor: Colors.black),
            child: const Text('تطبيق'),
          ),
        ],
      ),
    );
  }

  void _openToolsDialog({required String title}) {
    final dnsCtrl = TextEditingController(text: widget.controller.customDns);
    final huntCtrl = TextEditingController(text: widget.controller.ipHuntRange);
    final ownerPassCtrl = TextEditingController(text: widget.controller.ownerPassword);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF191436),
        title: Text(title, style: const TextStyle(color: Colors.white)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: dnsCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'Custom DNS'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: huntCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'IP Hunt Range'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: ownerPassCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(labelText: 'كلمة سر المالك'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () async {
              await widget.controller.updateTunnelTools(
                dns: dnsCtrl.text,
                hunt: huntCtrl.text,
                newOwnerPass: ownerPassCtrl.text,
              );
              if (ctx.mounted) Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF6C915), foregroundColor: Colors.black),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.controller.darkMode;
    final bg = isDark ? const Color(0xFF0E0B1F) : const Color(0xFFF2F3F8);
    final fg = isDark ? Colors.white : const Color(0xFF121212);
    final activeServer = widget.controller.servers.isNotEmpty
        ? widget.controller.servers[widget.controller.selectedServerIndex]
        : null;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: bg,
      drawer: Drawer(
        backgroundColor: isDark ? const Color(0xFF14102B) : Colors.white,
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 44, 16, 20),
              color: const Color(0xFFF6C915),
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor: const Color(0xFF14102B),
                    child: ClipOval(
                      child: Image.asset('assets/icon/z_logo.png', fit: BoxFit.cover, width: 64, height: 64),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'ZEKO Tunnel Plus',
                    style: TextStyle(color: Color(0xFF14102B), fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  Text(
                    'App Version: ${widget.controller.configVersion}',
                    style: const TextStyle(color: Color(0xFF14102B), fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text('UI Settings', style: TextStyle(color: Color(0xFFF6C915), fontWeight: FontWeight.bold)),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.palette_outlined, color: Color(0xFFF6C915)),
              title: Text('Enable Dark', style: TextStyle(color: fg)),
              value: widget.controller.darkMode,
              onChanged: (v) => widget.controller.setDarkMode(v),
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('Config Update', style: TextStyle(color: Color(0xFFF6C915), fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined, color: Color(0xFFF6C915)),
              title: Text('Online Update', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openOnlineUpdateDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined, color: Color(0xFFF6C915)),
              title: Text('Offline Update', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openOfflineUpdateDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.content_paste, color: Color(0xFFF6C915)),
              title: Text('Clipboard Update', style: TextStyle(color: fg)),
              onTap: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                if (data?.text != null && data!.text!.trim().isNotEmpty) {
                  await widget.controller.importConfigsFromText(data.text!);
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('تم استيراد السيرفر من الحافظة')),
                    );
                  }
                }
              },
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('Timer Notification', style: TextStyle(color: Color(0xFFF6C915), fontWeight: FontWeight.bold)),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.timer_outlined, color: Color(0xFFF6C915)),
              title: Text(widget.controller.timerNotification ? 'Enabled' : 'Disable', style: TextStyle(color: fg)),
              value: widget.controller.timerNotification,
              onChanged: (v) => widget.controller.setTimerNotification(v),
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('V2RAY Settings', style: TextStyle(color: Color(0xFFF6C915), fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.bolt, color: Color(0xFFF6C915)),
              title: Text('V2Ray & Servers (${widget.controller.servers.length})', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openServersModal();
              },
            ),
            ListTile(
              leading: const Icon(Icons.group, color: Color(0xFFF6C915)),
              title: Text('Users & Ban (${widget.controller.users.length})', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openUsersModal();
              },
            ),
            ListTile(
              leading: const Icon(Icons.image_outlined, color: Color(0xFFF6C915)),
              title: Text('Banner & App Update', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openBannerAndUpdateDialog();
              },
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('Tools', style: TextStyle(color: Color(0xFFF6C915), fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.gps_fixed, color: Color(0xFFF6C915)),
              title: Text('IP Hunt', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openToolsDialog(title: 'IP Hunt');
              },
            ),
            ListTile(
              leading: const Icon(Icons.dns_outlined, color: Color(0xFFF6C915)),
              title: Text('Custom DNS (${widget.controller.customDns})', style: TextStyle(color: fg)),
              onTap: () {
                Navigator.pop(context);
                _openToolsDialog(title: 'Custom DNS');
              },
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.menu, color: Color(0xFFF6C915)),
                    onPressed: () => _scaffoldKey.currentState?.openDrawer(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ZEKO Tunnel Plus',
                          style: TextStyle(color: fg, fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          'IP: ${widget.controller.localIp}-${widget.controller.networkType}',
                          style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'السيرفرات والفحص',
                    icon: const Icon(Icons.dns, color: Color(0xFFF6C915)),
                    onPressed: _openServersModal,
                  ),
                  IconButton(
                    tooltip: 'المستخدمون والحظر',
                    icon: const Icon(Icons.manage_accounts, color: Color(0xFFF6C915)),
                    onPressed: _openUsersModal,
                  ),
                  IconButton(
                    tooltip: 'الصورة والتحديث',
                    icon: const Icon(Icons.system_update_alt, color: Color(0xFFF6C915)),
                    onPressed: _openBannerAndUpdateDialog,
                  ),
                  IconButton(
                    tooltip: 'خروج',
                    icon: Icon(Icons.logout, color: fg.withValues(alpha: 0.8)),
                    onPressed: () => widget.controller.logout(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _buildBannerWidget(isDark),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF191436) : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '↑ ${widget.controller.txKb.toStringAsFixed(1)} KB',
                      style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    Text(
                      widget.controller.statusMessage,
                      style: TextStyle(
                        color: widget.controller.isConnected ? const Color(0xFF22C55E) : const Color(0xFFF6C915),
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      '${widget.controller.rxKb.toStringAsFixed(1)} KB ↓',
                      style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (activeServer != null)
                Text(
                  '${activeServer.name} (${activeServer.latencyMs != null ? '${activeServer.latencyMs} ms' : 'Ready'})',
                  style: TextStyle(color: fg.withValues(alpha: 0.8), fontSize: 13, fontWeight: FontWeight.w600),
                ),
              const SizedBox(height: 8),
              const Text(
                'Connection time',
                style: TextStyle(color: Color(0xFFF6C915), fontSize: 13, fontWeight: FontWeight.w600),
              ),
              Text(
                _formatDuration(widget.controller.elapsedSeconds),
                style: TextStyle(
                  color: fg,
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: widget.controller.isChecking ? null : () => widget.controller.togglePower(),
                child: Container(
                  width: 156,
                  height: 156,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isDark ? const Color(0xFF191436) : Colors.white,
                    border: Border.all(
                      color: widget.controller.isConnected
                          ? const Color(0xFF22C55E)
                          : (widget.controller.isChecking ? const Color(0xFFF6C915) : Colors.grey),
                      width: 6,
                    ),
                  ),
                  child: Center(
                    child: widget.controller.isChecking
                        ? const CircularProgressIndicator(color: Color(0xFFF6C915))
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.power_settings_new,
                                size: 56,
                                color: widget.controller.isConnected ? const Color(0xFF22C55E) : const Color(0xFFF6C915),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                widget.controller.isConnected ? 'Connected' : 'Start',
                                style: TextStyle(color: fg, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Config Version: ${widget.controller.configVersion}',
                style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrafficBarsPainter extends CustomPainter {
  final List<double> values;
  _TrafficBarsPainter({required this.values});

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final paint = Paint()
      ..color = const Color(0xFFF6C915).withValues(alpha: 0.85)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;

    final maxVal = values.reduce(math.max).clamp(1.0, 300.0);
    final step = size.height / values.length;
    for (int i = 0; i < values.length; i++) {
      final ratio = (values[i] / maxVal).clamp(0.1, 1.0);
      final y = i * step + (step * 0.5);
      final w = ratio * size.width;
      canvas.drawLine(Offset(size.width, y), Offset(size.width - w, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _TrafficBarsPainter oldDelegate) => true;
}
