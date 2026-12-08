import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, InternetAddress, Socket;
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_v2ray/flutter_v2ray.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'xray_profiles.dart';

// ───────────────────────── رنگ‌ها ─────────────────────────
const kBg = Color(0xFF0B1020);
const kCard = Color(0xFF151C33);
const kAccent = Color(0xFF00E5C3);
const kAccent2 = Color(0xFF7C5CFF);
const kWarn = Color(0xFFFFB020);
const kDanger = Color(0xFFFF5470);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SameniApp());
}

// ───────────────────────── مدل‌ها ─────────────────────────
class DnsPreset {
  final String id;
  final String name;
  final String primary;
  final String secondary;
  final bool builtin;

  const DnsPreset({
    required this.id,
    required this.name,
    this.primary = '',
    this.secondary = '',
    this.builtin = false,
  });

  List<String> get servers =>
      [primary, if (secondary.isNotEmpty) secondary];

  String get label {
    if (primary.isEmpty) return 'استفاده از DNS خود سرور';
    return secondary.isEmpty ? primary : '$primary  •  $secondary';
  }

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'p': primary, 's': secondary};

  factory DnsPreset.fromJson(Map<String, dynamic> j) => DnsPreset(
        id: j['id'],
        name: j['name'],
        primary: j['p'] ?? '',
        secondary: j['s'] ?? '',
      );
}

const List<DnsPreset> kDefaultDns = [
  DnsPreset(id: 'auto', name: 'خودکار', builtin: true),
  DnsPreset(
      id: 'cloudflare',
      name: 'Cloudflare',
      primary: '1.1.1.1',
      secondary: '1.0.0.1',
      builtin: true),
  DnsPreset(
      id: 'google',
      name: 'Google',
      primary: '8.8.8.8',
      secondary: '8.8.4.4',
      builtin: true),
  DnsPreset(
      id: 'quad9',
      name: 'Quad9',
      primary: '9.9.9.9',
      secondary: '149.112.112.112',
      builtin: true),
  DnsPreset(
      id: 'opendns',
      name: 'OpenDNS',
      primary: '208.67.222.222',
      secondary: '208.67.220.220',
      builtin: true),
  DnsPreset(
      id: 'adguard',
      name: 'AdGuard (بدون تبلیغ)',
      primary: '94.140.14.14',
      secondary: '94.140.15.15',
      builtin: true),
  DnsPreset(
      id: 'cloudflare_family',
      name: 'Cloudflare خانواده',
      primary: '1.1.1.3',
      secondary: '1.0.0.3',
      builtin: true),
  DnsPreset(
      id: 'shecan',
      name: 'شکن (Shecan)',
      primary: '178.22.122.100',
      secondary: '185.51.200.2',
      builtin: true),
  DnsPreset(
      id: 'electro',
      name: 'الکترو (Electro)',
      primary: '78.157.42.100',
      secondary: '78.157.42.101',
      builtin: true),
  DnsPreset(
      id: 'doh_cf',
      name: 'Cloudflare DoH',
      primary: 'https://cloudflare-dns.com/dns-query',
      builtin: true),
  DnsPreset(
      id: 'doh_google',
      name: 'Google DoH',
      primary: 'https://dns.google/dns-query',
      builtin: true),
  DnsPreset(
      id: 'doh_quad9',
      name: 'Quad9 DoH',
      primary: 'https://dns.quad9.net/dns-query',
      builtin: true),
];

/// آی‌پی‌های شناخته‌شدهٔ میزبان DoH؛ بدون این‌ها Xray برای پیدا کردن آدرس خود سرور DoH به DNS خودش نیاز دارد (حلقه)
const Map<String, List<String>> kDohHosts = {
  'cloudflare-dns.com': ['104.16.248.249', '104.16.249.249'],
  'one.one.one.one': ['1.1.1.1', '1.0.0.1'],
  'dns.google': ['8.8.8.8', '8.8.4.4'],
  'dns.quad9.net': ['9.9.9.9', '149.112.112.112'],
};

class ServerItem {
  final String name;
  final String link;
  ServerItem(this.name, this.link);
}

// ───────────────────────── ابزارها ─────────────────────────
String normalizeDigits(String s) {
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  final b = StringBuffer();
  for (final ch in s.runes) {
    final c = String.fromCharCode(ch);
    final i1 = fa.indexOf(c);
    final i2 = ar.indexOf(c);
    if (i1 >= 0) {
      b.write(i1);
    } else if (i2 >= 0) {
      b.write(i2);
    } else if (c == '٫' || c == '،') {
      b.write('.');
    } else {
      b.write(c);
    }
  }
  return b.toString().trim();
}

bool validDns(String v) {
  final ip4 = RegExp(
      r'^((25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(25[0-5]|2[0-4]\d|1?\d?\d)$');
  final ip6 = RegExp(r'^[0-9a-fA-F:]{3,39}$');
  if (ip4.hasMatch(v)) return true;
  if (v.contains(':') && !v.contains('/') && ip6.hasMatch(v)) return true;
  if (v.startsWith('https://') && v.length > 12 && !v.contains(' ')) {
    return true;
  }
  return false;
}

String fmtBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) {
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

// منابع عمومی کانفیگ رایگان (همهٔ آدرس‌ها هنگام تحویل تست شده و فعال بودند)
// اگر منبعی از کار افتاد، برنامه بقیه را ادامه می‌دهد؛ منابع دلخواه را هم
// می‌توانید از «اشتراک دلخواه» اضافه کنید.
const String _gh = 'https://raw.githubusercontent.com';
const List<String> kSources = [
  'https://github.com/Au1rxx/free-vpn-subscriptions/raw/main/output/v2ray-base64.txt',
  '$_gh/nyeinkokoaung404/V2ray-Configs/main/configs/proxy_configs_tested.txt',
  '$_gh/MatinGhanbari/v2ray-configs/main/subscriptions/v2ray/super-sub.txt',
  '$_gh/Danialsamadi/v2go/main/AllConfigsSub.txt',
  '$_gh/ermaozi/get_subscribe/main/subscribe/v2ray.txt',
  '$_gh/peasoft/NoMoreWalls/master/list_raw.txt',
  '$_gh/ts-sf/fly/main/v2',
  '$_gh/Pawdroid/Free-servers/main/sub',
  '$_gh/mahdibland/V2RayAggregator/master/sub/sub_merge.txt',
];

// ───────────────────────── تنظیمات برنامه ─────────────────────────
const List<String> kLanSubnets = [
  '10.0.0.0/8',
  '172.16.0.0/12',
  '192.168.0.0/16',
];

// پیش‌تنظیم‌های Fragment (ضد DPI): [طول بسته، فاصله]
const Map<int, List<String>> kFragPresets = {
  1: ['100-200', '10-20'],
  2: ['10-100', '10-20'],
  3: ['1-5', '5-10'],
};

// برنامه‌هایی که معمولاً بهتر است بدون VPN کار کنند (اگر نصب نباشند بی‌اثرند)
const List<MapEntry<String, String>> kBypassPresets = [
  MapEntry('دیجی‌کالا', 'com.digikala'),
  MapEntry('اسنپ', 'cab.snapp.passenger'),
  MapEntry('دیوار', 'ir.divar'),
  MapEntry('بله', 'ir.nasim'),
  MapEntry('روبیکا', 'ir.resaneh1.iptv'),
];

class AppSettings {
  bool autoConnect = false;
  bool autoReconnect = true;
  bool autoFailover = true;
  bool dedicatedFirst = true;
  bool autoFindWhenEmpty = true;
  int connectTimeout = 15;
  int watchdogSec = 45; // 0 = خاموش
  bool proxyOnly = false;
  bool bypassLan = true;
  bool iranDirect = false;
  bool blockQuic = false;
  bool ipv6 = false;
  int fragmentLevel = 0; // 0 خاموش ، ۱ سبک ، ۲ متوسط ، ۳ قوی
  bool mux = false;
  String logLevel = 'warning';
  bool haptics = true;
  List<String> bypassApps = [];

  Map<String, dynamic> toJson() => {
        'autoConnect': autoConnect,
        'autoReconnect': autoReconnect,
        'autoFailover': autoFailover,
        'dedicatedFirst': dedicatedFirst,
        'autoFindWhenEmpty': autoFindWhenEmpty,
        'connectTimeout': connectTimeout,
        'watchdogSec': watchdogSec,
        'proxyOnly': proxyOnly,
        'bypassLan': bypassLan,
        'iranDirect': iranDirect,
        'blockQuic': blockQuic,
        'ipv6': ipv6,
        'fragmentLevel': fragmentLevel,
        'mux': mux,
        'logLevel': logLevel,
        'haptics': haptics,
        'bypassApps': bypassApps,
      };

  void applyJson(Map<String, dynamic> j) {
    if (j['autoConnect'] is bool) autoConnect = j['autoConnect'];
    if (j['autoReconnect'] is bool) autoReconnect = j['autoReconnect'];
    if (j['autoFailover'] is bool) autoFailover = j['autoFailover'];
    if (j['dedicatedFirst'] is bool) dedicatedFirst = j['dedicatedFirst'];
    if (j['autoFindWhenEmpty'] is bool) {
      autoFindWhenEmpty = j['autoFindWhenEmpty'];
    }
    if (j['connectTimeout'] is int) connectTimeout = j['connectTimeout'];
    if (j['watchdogSec'] is int) watchdogSec = j['watchdogSec'];
    if (j['proxyOnly'] is bool) proxyOnly = j['proxyOnly'];
    if (j['bypassLan'] is bool) bypassLan = j['bypassLan'];
    if (j['iranDirect'] is bool) iranDirect = j['iranDirect'];
    if (j['blockQuic'] is bool) blockQuic = j['blockQuic'];
    if (j['ipv6'] is bool) ipv6 = j['ipv6'];
    if (j['fragmentLevel'] is int) fragmentLevel = j['fragmentLevel'];
    if (j['mux'] is bool) mux = j['mux'];
    if (j['logLevel'] is String) logLevel = j['logLevel'];
    if (j['haptics'] is bool) haptics = j['haptics'];
    if (j['bypassApps'] is List) {
      bypassApps = List<String>.from(j['bypassApps']);
    }
  }
}

// ───────────────────────── کنترلر ─────────────────────────
/// فایل‌های داده‌ای که فرض می‌شود در asset موتور هستند.
/// ⚠️ باید با پلاگین واقعی تأیید شود؛ اگر geoip/geosite سفارشی دارید نامش را اینجا اضافه کنید.
const Set<String> kEngineDataFiles = {'geoip.dat', 'geosite.dat'};

class XrayProfile {
  final String id;
  String name;
  String json;
  bool compat; // تبدیل ext:*.dat:private به geoip:private (فقط با رضایت کاربر)
  XrayProfile(this.id, this.name, this.json, {this.compat = false});
  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'json': json, 'compat': compat};
  factory XrayProfile.fromJson(Map<String, dynamic> j) => XrayProfile(
      j['id'].toString(), j['name'].toString(), j['json'].toString(),
      compat: j['compat'] == true);
  bool get isFull {
    final r = parseProfileJson(json);
    return r.error == null && XrayProfileMerger.isFullConfig(r.value!);
  }
}

class AppController extends ChangeNotifier {
  late final FlutterV2ray v2ray;
  late SharedPreferences prefs;

  // جستجوی خودکار
  bool finding = false;
  bool _cancelFind = false;
  String findStatus = '';
  double findProgress = -1; // -1 = نامشخص
  List<String> customSources = [];
  List<ServerItem> pendingBad = []; // سرورهای ناسالم پیداشده (اختیاری)

  // حالت DNS
  bool applyDnsOnVpn = true; // اعمال DNS روی اتصال VPN
  bool dnsOnlyActive = false; // اتصال فعلی از نوع «فقط DNS» است
  final List<int> speedHistory = [];
  DateTime _startedAt = DateTime.fromMillisecondsSinceEpoch(0);

  V2RayStatus status = V2RayStatus();
  List<ServerItem> servers = [];
  List<DnsPreset> customDns = [];
  int selectedServer = -1;
  String selectedDnsId = 'auto';
  final Map<String, int> pings = {}; // -2 = در حال تست ، -1 = ناموفق
  bool busy = false;
  bool ready = false;
  // تنظیمات و سرور اختصاصی
  AppSettings opt = AppSettings();
  List<ServerItem> dedicated = [];
  String? activeLink; // لینک سروری که الان وصل است
  String connectNote = ''; // پیام وضعیت هنگام تلاش برای اتصال
  bool settingsDirty = false; // تنظیمات عوض شده ولی هنوز روی اتصال فعلی اعمال نشده
  bool _chaining = false;
  Timer? _startTimer;
  List<XrayProfile> xrayProfiles = [];
  String activeXrayProfileId = '';
  String lastProfileNote = ''; // نتیجهٔ آخرین تلاش برای اعمال پروفایل فعال
  bool _cancelChain = false;
  bool _userStopped = true;
  bool _wasConnected = false;
  int _wdFails = 0;
  Timer? _wd;
  final List<DateTime> _reconnects = [];


  bool get connected => status.state == 'CONNECTED';
  bool get connecting => status.state == 'CONNECTING' || busy;

  List<DnsPreset> get allDns => [...kDefaultDns, ...customDns];

  DnsPreset get currentDns => allDns.firstWhere(
        (d) => d.id == selectedDnsId,
        orElse: () => kDefaultDns.first,
      );

  ServerItem? get currentServer =>
      (selectedServer >= 0 && selectedServer < servers.length)
          ? servers[selectedServer]
          : null;

  Future<void> init() async {
    v2ray = FlutterV2ray(onStatusChanged: (s) {
      status = s;
      if (s.state == 'CONNECTED') {
        _startTimer?.cancel();
        busy = false;
        _wasConnected = true;
        speedHistory.add(s.downloadSpeed);
        if (speedHistory.length > 40) speedHistory.removeAt(0);
      } else if (s.state == 'DISCONNECTED') {
        final fresh = _chaining ||
            (busy &&
                DateTime.now().difference(_startedAt) <
                    const Duration(seconds: 4));
        if (!fresh) {
          final unexpected = _wasConnected && !_userStopped && !dnsOnlyActive;
          busy = false;
          dnsOnlyActive = false;
          _wasConnected = false;
          speedHistory.clear();
          if (unexpected && opt.autoReconnect) _scheduleReconnect();
        }
      }
      notifyListeners();
    });
    await v2ray.initializeV2Ray();
    prefs = await SharedPreferences.getInstance();
    _load();
    ready = true;
    _restartWatchdog();
    notifyListeners();
    if (servers.isEmpty && dedicated.isEmpty && opt.autoFindWhenEmpty) {
      findServers();
    }
    if (opt.autoConnect && (servers.isNotEmpty || dedicated.isNotEmpty)) {
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (!connected && !busy) toggle();
      });
    }
  }

  void _load() {
    try {
      final s = prefs.getString('servers');
      if (s != null) {
        servers = (jsonDecode(s) as List)
            .map((e) => ServerItem(e['name'], e['link']))
            .toList();
      }
      final d = prefs.getString('custom_dns');
      if (d != null) {
        customDns = (jsonDecode(d) as List)
            .map((e) => DnsPreset.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      customSources = prefs.getStringList('custom_sources') ?? [];
      final xp = prefs.getString('xray_profiles');
      if (xp != null) {
        xrayProfiles = (jsonDecode(xp) as List)
            .map((e) => XrayProfile.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      activeXrayProfileId = prefs.getString('active_xray_profile') ?? '';
      selectedServer = prefs.getInt('selected_server') ?? -1;
      selectedDnsId = prefs.getString('selected_dns') ?? 'auto';
      applyDnsOnVpn = prefs.getBool('apply_dns_vpn') ?? true;
      final st = prefs.getString('settings');
      if (st != null) {
        opt.applyJson(Map<String, dynamic>.from(jsonDecode(st)));
      }
      final dd = prefs.getString('dedicated');
      if (dd != null) {
        dedicated = (jsonDecode(dd) as List)
            .map((e) => ServerItem(e['name'], e['link']))
            .toList();
      }
      if (selectedServer >= servers.length) selectedServer = -1;
      if (selectedServer < 0 && servers.isNotEmpty) selectedServer = 0;
    } catch (_) {}
  }

  Future<void> _save() async {
    await prefs.setString(
        'servers',
        jsonEncode(servers
            .map((e) => {'name': e.name, 'link': e.link})
            .toList()));
    await prefs.setString(
        'custom_dns', jsonEncode(customDns.map((e) => e.toJson()).toList()));
    await prefs.setString('xray_profiles',
        jsonEncode(xrayProfiles.map((e) => e.toJson()).toList()));
    await prefs.setString('active_xray_profile', activeXrayProfileId);
    await prefs.setInt('selected_server', selectedServer);
    await prefs.setString('selected_dns', selectedDnsId);
    await prefs.setBool('apply_dns_vpn', applyDnsOnVpn);
    await prefs.setStringList('custom_sources', customSources);
    await prefs.setString('settings', jsonEncode(opt.toJson()));
    await prefs.setString(
        'dedicated',
        jsonEncode(dedicated
            .map((e) => {'name': e.name, 'link': e.link})
            .toList()));
  }

  // ───── اتصال ─────
  // بلوک dns: برای DoH آدرس میزبان از hosts می‌آید، یا یک سرور bootstrap ساده فقط برای همان میزبان
  Map<String, dynamic> _dnsBlock(DnsPreset dns) {
    final servers = <dynamic>[];
    final hosts = <String, dynamic>{};
    for (final sv in dns.servers) {
      if (sv.startsWith('https')) {
        final h = Uri.tryParse(sv)?.host ?? '';
        if (kDohHosts.containsKey(h)) {
          hosts[h] = kDohHosts[h];
        } else if (h.isNotEmpty) {
          servers.add({
            'address': '1.1.1.1',
            'domains': ['full:$h'],
          });
        }
      }
    }
    servers.addAll(dns.servers);
    return {
      'servers': servers,
      if (hosts.isNotEmpty) 'hosts': hosts,
      'queryStrategy': opt.ipv6 ? 'UseIP' : 'UseIPv4',
    };
  }

  /// تست واقعی: حل یک نام از طریق resolver سیستم (که روی VPN از مسیر Xray می‌گذرد). فقط سرعت و موفقیت را می‌سنجد، نه اینکه کدام DNS جواب داده.
  Future<String> testDns() async {
    const hosts = ['cloudflare.com', 'wikipedia.org', 'example.com'];
    final sw = Stopwatch()..start();
    for (final h in hosts) {
      try {
        final r = await InternetAddress.lookup(h)
            .timeout(const Duration(seconds: 6));
        if (r.isNotEmpty) {
          return 'حل نام موفق: $h در ${sw.elapsedMilliseconds}ms';
        }
      } on TimeoutException {
        // نام بعدی
      } catch (_) {
        // نام بعدی
      }
    }
    return 'هیچ نامی حل نشد؛ DNS یا مسیر ترافیک مشکل دارد';
  }

  void _applyDns(Map<String, dynamic> cfg, DnsPreset dns) {
    cfg['dns'] = _dnsBlock(dns);
    final outs = List<dynamic>.from((cfg['outbounds'] as List?) ?? []);
    if (!outs.any((o) => o is Map && o['tag'] == 'dns-out')) {
      outs.add({'tag': 'dns-out', 'protocol': 'dns'});
    }
    cfg['outbounds'] = outs;
    final routing = Map<String, dynamic>.from((cfg['routing'] as Map?) ?? {});
    final rules = List<dynamic>.from((routing['rules'] as List?) ?? []);
    if (!rules.any((r) => r is Map && r['outboundTag'] == 'dns-out')) {
      rules.insert(0, {'type': 'field', 'port': '53', 'outboundTag': 'dns-out'});
    }
    routing['rules'] = rules;
    cfg['routing'] = routing;
  }

  bool _usesVision(Map po) {
    try {
      final u = (((po['settings'] as Map)['vnext'] as List)[0]['users'] as List)[0];
      return (u['flow'] ?? '').toString().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // اعمال تنظیمات کاربر روی کانفیگ نهایی
  void _applyOptions(Map<String, dynamic> cfg) {
    final log = Map<String, dynamic>.from((cfg['log'] as Map?) ?? {});
    log['loglevel'] = opt.logLevel;
    cfg['log'] = log;

    final outs = List<dynamic>.from((cfg['outbounds'] as List?) ?? []);
    bool hasTag(String t) => outs.any((o) => o is Map && o['tag'] == t);
    if (!hasTag('direct')) {
      outs.add({'tag': 'direct', 'protocol': 'freedom', 'settings': {}});
    }
    if (!hasTag('block')) {
      outs.add({'tag': 'block', 'protocol': 'blackhole', 'settings': {}});
    }

    var pi = outs.indexWhere((o) => o is Map && o['tag'] == 'proxy');
    if (pi < 0) {
      pi = outs.indexWhere((o) =>
          o is Map && !['freedom', 'blackhole', 'dns'].contains(o['protocol']));
    }
    if (pi >= 0) {
      final po = Map<String, dynamic>.from(outs[pi] as Map);
      final proto = (po['protocol'] ?? '').toString();
      if (opt.fragmentLevel > 0 &&
          ['vless', 'vmess', 'trojan'].contains(proto)) {
        final fp = kFragPresets[opt.fragmentLevel] ?? kFragPresets[1]!;
        if (!hasTag('fragment')) {
          outs.add({
            'tag': 'fragment',
            'protocol': 'freedom',
            'settings': {
              'fragment': {
                'packets': 'tlshello',
                'length': fp[0],
                'interval': fp[1],
              },
            },
          });
        }
        final ss = Map<String, dynamic>.from((po['streamSettings'] as Map?) ?? {});
        final so = Map<String, dynamic>.from((ss['sockopt'] as Map?) ?? {});
        so['dialerProxy'] = 'fragment';
        ss['sockopt'] = so;
        po['streamSettings'] = ss;
      }
      if (opt.mux && !_usesVision(po)) {
        po['mux'] = {'enabled': true, 'concurrency': 8};
      }
      outs[pi] = po;
    }
    cfg['outbounds'] = outs;

    if (!opt.ipv6 && cfg['dns'] is Map) {
      final d = Map<String, dynamic>.from(cfg['dns'] as Map);
      d['queryStrategy'] = 'UseIPv4';
      cfg['dns'] = d;
    }

    final extra = <Map<String, dynamic>>[];
    if (opt.blockQuic) {
      extra.add({
        'type': 'field',
        'network': 'udp',
        'port': '443',
        'outboundTag': 'block',
      });
    }
    if (opt.iranDirect) {
      extra.add({
        'type': 'field',
        'domain': [r'regexp:.*\.ir$'],
        'outboundTag': 'direct',
      });
      extra.add({
        'type': 'field',
        'ip': ['geoip:ir'],
        'outboundTag': 'direct',
      });
    }
    if (extra.isNotEmpty) {
      final routing = Map<String, dynamic>.from((cfg['routing'] as Map?) ?? {});
      final rules = List<dynamic>.from((routing['rules'] as List?) ?? []);
      final at = (rules.isNotEmpty &&
              rules[0] is Map &&
              (rules[0] as Map)['outboundTag'] == 'dns-out')
          ? 1
          : 0;
      rules.insertAll(at, extra);
      routing['rules'] = rules;
      if (opt.iranDirect) routing['domainStrategy'] = 'IPIfNonMatch';
      cfg['routing'] = routing;
    }
  }

  // ───── سرور از نوع کانفیگ JSON کامل ─────
  static bool isJsonLink(String l) => l.trimLeft().startsWith('{');

  String _fullConfigOf(String link) => isJsonLink(link)
      ? link
      : FlutterV2ray.parseFromURL(link).getFullConfiguration();

  String lastAddNote = '';

  Future<int> _addJsonServer(String text, List<ServerItem> list, String label) async {
    lastAddNote = '';
    final parsed = parseProfileJson(text);
    if (parsed.error != null) {
      lastAddNote = parsed.error!;
      return 0;
    }
    final cfg = parsed.value!;
    final r = XrayProfileMerger.validateStandalone(cfg,
        availableDataFiles: kEngineDataFiles);
    if (r.errors.isNotEmpty) {
      lastAddNote = r.errors.first.message;
      return 0;
    }
    final outs = (cfg['outbounds'] as List).whereType<Map>();
    final proxy = outs.where((o) => o['tag'] == 'proxy');
    if (proxy.isNotEmpty && XrayProfileMerger.isPlaceholderProxy(proxy.first)) {
      lastAddNote =
          'هشدار: proxy این کانفیگ یک socks محلی (127.0.0.1) است، نه سرور واقعی؛ بدون برنامهٔ دیگری که روی آن پورت گوش بدهد وصل نمی‌شود';
    }
    final name0 = (cfg['remarks'] ?? '').toString().trim();
    final link = jsonEncode(cfg);
    if (list.any((s) => s.link == link)) return 0;
    list.add(ServerItem(name0.isEmpty ? '$label JSON ${list.length + 1}' : name0, link));
    if (identical(list, servers) && selectedServer < 0) selectedServer = 0;
    await _save();
    notifyListeners();
    return 1;
  }

  String _buildConfig(String link) {
    if (isJsonLink(link)) {
      // سرور JSON: همان‌طور که هست اجرا می‌شود (فقط ترتیب inbound برای پلاگین و حذف remarks)
      final c = jsonDecode(link) as Map<String, dynamic>..remove('remarks');
      XrayProfileMerger.orderInboundsForPlugin(c, <Finding>[]);
      return jsonEncode(c);
    }
    final parsed = FlutterV2ray.parseFromURL(link);
    final cfg =
        jsonDecode(parsed.getFullConfiguration()) as Map<String, dynamic>;
    if (applyDnsOnVpn && currentDns.primary.isNotEmpty) {
      _applyDns(cfg, currentDns);
    }
    _applyOptions(cfg);
    return jsonEncode(_withProfile(cfg));
  }

  XrayProfile? get activeXrayProfile {
    for (final p in xrayProfiles) {
      if (p.id == activeXrayProfileId) return p;
    }
    return null;
  }

  // ادغام پروفایل فعال؛ در صورت خطای مسدودکننده، اتصال بدون پروفایل ادامه می‌یابد (هرگز کانفیگ اصلی خراب نمی‌شود)
  Map<String, dynamic> _withProfile(Map<String, dynamic> cfg) {
    lastProfileNote = '';
    final p = activeXrayProfile;
    if (p == null) return cfg;
    final parsed = parseProfileJson(p.json);
    if (parsed.error != null) {
      lastProfileNote = 'پروفایل «${p.name}» نامعتبر است و اعمال نشد';
      return cfg;
    }
    final r = XrayProfileMerger.isFullConfig(parsed.value!)
        ? XrayProfileMerger.applyTemplate(cfg, parsed.value!,
            availableDataFiles: kEngineDataFiles, geoCompat: p.compat)
        : XrayProfileMerger.merge(cfg, parsed.value!,
            availableDataFiles: kEngineDataFiles);
    final blocking = r.errors.where((e) => e.code != 'missing_inbound').toList();
    if (blocking.isNotEmpty) {
      lastProfileNote =
          'پروفایل «${p.name}» اعمال نشد: ${blocking.first.message}';
      return cfg;
    }
    return r.config;
  }

  /// بررسی پروفایل روی کانفیگ سرور فعلی (بدون اتصال)
  List<Finding> checkXrayProfile(String json, {bool compat = false}) {
    final parsed = parseProfileJson(json);
    if (parsed.error != null) {
      return [Finding(Severity.error, 'invalid_json', parsed.error!)];
    }
    final link = (currentServer ?? (dedicated.isNotEmpty ? dedicated.first : null))?.link;
    if (link == null) {
      return const [
        Finding(Severity.warning, 'no_base',
            'سروری برای بررسی ارجاع‌ها نیست؛ ابتدا یک سرور اضافه کنید')
      ];
    }
    try {
      final base = jsonDecode(_fullConfigOf(link))
          as Map<String, dynamic>;
      _applyOptions(base);
      return (XrayProfileMerger.isFullConfig(parsed.value!)
              ? XrayProfileMerger.applyTemplate(base, parsed.value!,
                  availableDataFiles: kEngineDataFiles, geoCompat: compat)
              : XrayProfileMerger.merge(base, parsed.value!,
                  availableDataFiles: kEngineDataFiles))
          .findings;
    } catch (_) {
      return const [
        Finding(Severity.error, 'base_failed', 'کانفیگ سرور فعلی قابل خواندن نیست')
      ];
    }
  }

  Future<String?> saveXrayProfile(String? id, String name, String json,
      {bool compat = false}) async {
    if (name.trim().isEmpty) return 'نام پروفایل را وارد کنید';
    final parsed = parseProfileJson(json);
    if (parsed.error != null) return parsed.error;
    if (id == null) {
      final nid = DateTime.now().microsecondsSinceEpoch.toString();
      xrayProfiles.add(XrayProfile(nid, name.trim(), json.trim(), compat: compat));
    } else {
      final i = xrayProfiles.indexWhere((e) => e.id == id);
      if (i < 0) return 'پروفایل پیدا نشد';
      xrayProfiles[i]
        ..name = name.trim()
        ..json = json.trim()
        ..compat = compat;
    }
    await _save();
    settingsDirty = connected;
    notifyListeners();
    return null;
  }

  Future<void> deleteXrayProfile(String id) async {
    xrayProfiles.removeWhere((e) => e.id == id);
    if (activeXrayProfileId == id) activeXrayProfileId = '';
    await _save();
    notifyListeners();
  }

  Future<void> setActiveXrayProfile(String id) async {
    activeXrayProfileId = (activeXrayProfileId == id) ? '' : id;
    await _save();
    settingsDirty = connected;
    notifyListeners();
  }

  // پیکربندی «فقط DNS»: همهٔ ترافیک مستقیم می‌رود، ولی درخواست‌های DNS با سرور انتخابی حل می‌شوند
  String _buildDnsOnlyConfig(DnsPreset dns) {
    final cfg = <String, dynamic>{
      'log': {'loglevel': 'warning'},
      'dns': _dnsBlock(dns),
      'inbounds': [
        {
          'tag': 'socks',
          'port': 10808,
          'listen': '127.0.0.1',
          'protocol': 'socks',
          'settings': {'auth': 'noauth', 'udp': true, 'userLevel': 8},
          'sniffing': {
            'enabled': true,
            'destOverride': ['http', 'tls'],
          },
        },
      ],
      'outbounds': [
        {
          'tag': 'direct',
          'protocol': 'freedom',
          'settings': {'domainStrategy': 'UseIP'},
        },
        {'tag': 'block', 'protocol': 'blackhole', 'settings': {}},
        {'tag': 'dns-out', 'protocol': 'dns'},
      ],
      'routing': {
        'domainStrategy': 'AsIs',
        'rules': [
          {'type': 'field', 'port': '53', 'outboundTag': 'dns-out'},
        ],
      },
    };
    return jsonEncode(cfg);
  }

  Future<String?> _start(String remark, String cfg,
      {required bool dnsOnly}) async {
    try {
      if (!await v2ray.requestPermission()) return 'دسترسی VPN داده نشد';
      busy = true;
      dnsOnlyActive = dnsOnly;
      _startedAt = DateTime.now();
      notifyListeners();
      await v2ray.startV2Ray(
        remark: remark,
        config: cfg,
        proxyOnly: dnsOnly ? false : opt.proxyOnly,
        bypassSubnets: (dnsOnly || !opt.bypassLan) ? null : kLanSubnets,
        blockedApps:
            (dnsOnly || opt.bypassApps.isEmpty) ? null : opt.bypassApps,
      );
      _startTimer?.cancel();
      _startTimer = Timer(const Duration(seconds: 25), () {
        if (busy && !connected && !_chaining) {
          busy = false;
          dnsOnlyActive = false;
          notifyListeners();
        }
      });
    } catch (e) {
      busy = false;
      dnsOnlyActive = false;
      notifyListeners();
      return 'اتصال برقرار نشد';
    }
    return null;
  }

  void _stop() {
    _startTimer?.cancel();
    _userStopped = true;
    _cancelChain = true;
    v2ray.stopV2Ray();
    busy = false;
    dnsOnlyActive = false;
    notifyListeners();
  }

  Future<String?> toggle() async {
    if (connected || status.state == 'CONNECTING' || busy) {
      _stop();
      return null;
    }
    final cands = _candidates();
    if (cands.isEmpty) {
      return 'ابتدا از تب «سرورها» یا «تنظیمات» یک سرور اضافه کنید';
    }
    return _runChain(cands);
  }

  Future<String?> toggleDnsOnly() async {
    if (connected || busy) {
      if (dnsOnlyActive) {
        _stop();
        return null;
      }
      return 'ابتدا اتصال VPN فعلی را قطع کنید';
    }
    var d = currentDns;
    if (d.primary.isEmpty) {
      // «خودکار» سرور مشخصی ندارد؛ به‌جای رد کردن، Cloudflare انتخاب می‌شود
      d = kDefaultDns.firstWhere((e) => e.id == 'cloudflare',
          orElse: () => kDefaultDns.firstWhere((e) => e.primary.isNotEmpty));
      selectedDnsId = d.id;
      await _save();
    }
    _userStopped = false;
    return _start('DNS • ${d.name}', _buildDnsOnlyConfig(d), dnsOnly: true);
  }

  Future<void> setApplyDnsOnVpn(bool v) async {
    applyDnsOnVpn = v;
    await _save();
    notifyListeners();
  }

  // ───── تنظیمات ─────
  Future<void> setOpt(void Function(AppSettings) f,
      {bool network = false}) async {
    f(opt);
    if (network && connected && !dnsOnlyActive) settingsDirty = true;
    if (opt.haptics) HapticFeedback.selectionClick();
    await _save();
    _restartWatchdog();
    notifyListeners();
  }

  Future<void> resetSettings() async {
    opt = AppSettings();
    if (connected && !dnsOnlyActive) settingsDirty = true;
    await _save();
    _restartWatchdog();
    notifyListeners();
  }

  ServerItem? get activeServer {
    final l = activeLink;
    if (l == null) return null;
    for (final s in [...dedicated, ...servers]) {
      if (s.link == l) return s;
    }
    return null;
  }

  bool get activeIsDedicated =>
      activeLink != null && dedicated.any((s) => s.link == activeLink);

  // ───── منطق اتصال هوشمند ─────
  int _pingKey(String link) {
    final p = pings[link];
    if (p == null) return 5000; // هنوز تست نشده
    if (p == -2) return 5000;
    if (p == -1) return 100000; // ناموفق → آخر صف
    return p;
  }

  List<ServerItem> _byPing(List<ServerItem> l) {
    final idx = <String, int>{};
    for (var i = 0; i < l.length; i++) {
      idx[l[i].link] = i;
    }
    final c = [...l];
    c.sort((a, b) {
      final d = _pingKey(a.link).compareTo(_pingKey(b.link));
      return d != 0 ? d : idx[a.link]!.compareTo(idx[b.link]!);
    });
    return c;
  }

  // ترتیب تلاش برای اتصال: سرور اختصاصی ← سرور انتخاب‌شده ← بقیه (سالم‌ترها اول)
  List<ServerItem> _candidates({String? prefer, String? skip}) {
    final out = <ServerItem>[];
    final seen = <String>{};
    void add(ServerItem? x) {
      if (x == null || x.link == skip) return;
      if (seen.add(x.link)) out.add(x);
    }

    if (prefer != null) {
      for (final s in [...dedicated, ...servers]) {
        if (s.link == prefer) add(s);
      }
    }
    if (opt.dedicatedFirst) {
      _byPing(dedicated).forEach(add);
      add(currentServer);
    } else {
      add(currentServer);
      _byPing(dedicated).forEach(add);
    }
    _byPing(servers).forEach(add);
    if (!opt.autoFailover) return out.take(1).toList();
    return out.take(8).toList();
  }

  // صبر تا توقف کامل اتصال قبلی (حداکثر ۴ ثانیه)
  Future<void> _waitStopped() async {
    await Future.delayed(const Duration(milliseconds: 500));
    for (var i = 0; i < 14 && connected; i++) {
      await Future.delayed(const Duration(milliseconds: 250));
    }
  }

  Future<bool> _waitConnected(Duration d) async {
    final end = DateTime.now().add(d);
    while (DateTime.now().isBefore(end)) {
      if (connected) return true;
      if (_cancelChain) return false;
      await Future.delayed(const Duration(milliseconds: 250));
    }
    return connected;
  }

  Future<String?> _runChain(List<ServerItem> cands,
      {bool stopFirst = false}) async {
    if (_chaining) return null;
    _chaining = true;
    _cancelChain = false;
    _userStopped = false;
    busy = true;
    notifyListeners();
    String? err = 'اتصال برقرار نشد';
    try {
      if (stopFirst) {
        v2ray.stopV2Ray();
        await _waitStopped();
      }
      if (!await v2ray.requestPermission()) {
        err = 'دسترسی VPN داده نشد';
        return err;
      }
      for (var i = 0; i < cands.length && !_cancelChain; i++) {
        final sv = cands[i];
        connectNote =
            cands.length > 1 ? 'تلاش ${i + 1} از ${cands.length}: ${sv.name}' : '';
        notifyListeners();
        String cfg;
        try {
          cfg = _buildConfig(sv.link);
        } catch (_) {
          pings[sv.link] = -1;
          continue;
        }
        final e = await _start(sv.name, cfg, dnsOnly: false);
        if (e != null) {
          err = e;
          continue;
        }
        final ok = await _waitConnected(Duration(seconds: opt.connectTimeout));
        if (ok) {
          final idx = servers.indexWhere((x) => x.link == sv.link);
          if (idx >= 0) selectedServer = idx;
          activeLink = sv.link;
          settingsDirty = false;
          _wdFails = 0;
          connectNote = '';
          err = null;
          await _save();
          return null;
        }
        if (_cancelChain) break;
        pings[sv.link] = -1;
        v2ray.stopV2Ray();
        await _waitStopped();
      }
      if (_cancelChain) err = null;
      return err;
    } finally {
      _chaining = false;
      connectNote = '';
      if (!connected) busy = false;
      notifyListeners();
    }
  }

  void _scheduleReconnect() {
    final now = DateTime.now();
    _reconnects.removeWhere((t) => now.difference(t) > const Duration(minutes: 3));
    if (_reconnects.length >= 4) return; // جلوگیری از حلقهٔ بی‌پایان
    _reconnects.add(now);
    final prefer = activeLink;
    Future.delayed(const Duration(seconds: 2), () async {
      if (connected || busy || _chaining || _userStopped) return;
      final cands = _candidates(prefer: prefer);
      if (cands.isEmpty) return;
      await _runChain(cands);
    });
  }

  void _restartWatchdog() {
    _wd?.cancel();
    _wd = null;
    if (opt.watchdogSec <= 0) return;
    _wd = Timer.periodic(Duration(seconds: opt.watchdogSec), (_) {
      _healthCheck();
    });
  }

  // بررسی سلامت: سرور فعلی هنوز پاسخ می‌دهد؟ اگر دو بار پشت سر هم نداد → سرور بعدی
  Future<void> _healthCheck() async {
    if (!connected || _chaining || dnsOnlyActive || busy) return;
    final cur = activeServer;
    if (cur == null) return;
    var ok = false;
    try {
      final cfg = _fullConfigOf(cur.link);
      final d = await v2ray
          .getServerDelay(config: cfg)
          .timeout(const Duration(seconds: 10));
      ok = d > 0;
      if (ok) pings[cur.link] = d;
    } catch (_) {
      ok = false;
    }
    if (ok) {
      _wdFails = 0;
      return;
    }
    _wdFails++;
    if (_wdFails < 2) return;
    _wdFails = 0;
    if (!opt.autoFailover) return;
    final cands = _candidates(skip: cur.link);
    if (cands.isEmpty) return;
    pings[cur.link] = -1;
    await _runChain(cands, stopFirst: true);
  }

  // اعمال فوری تنظیمات جدید روی اتصال فعلی
  Future<String?> applyNow() async {
    if (!connected || dnsOnlyActive) return null;
    final cands = _candidates(prefer: activeLink);
    if (cands.isEmpty) return null;
    return _runChain(cands, stopFirst: true);
  }

  // ───── سرور اختصاصی ─────
  Future<int> addDedicated(String text) async {
    if (isJsonLink(text)) return _addJsonServer(text.trim(), dedicated, 'اختصاصی');
    final lines = text
        .split(RegExp(r'[\r\n\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final links = <String>[];
    for (final l in lines) {
      if (l.startsWith('http://') || l.startsWith('https://')) {
        final t = await _fetch(l);
        if (t != null) links.addAll(_extractLinks(t));
      } else {
        links.add(l);
      }
    }
    var added = 0;
    for (final l in links) {
      if (dedicated.any((s) => s.link == l)) continue;
      try {
        final p = FlutterV2ray.parseFromURL(l);
        final name =
            p.remark.isEmpty ? 'اختصاصی ${dedicated.length + 1}' : p.remark;
        dedicated.add(ServerItem(name, l));
        added++;
      } catch (_) {}
    }
    await _save();
    notifyListeners();
    return added;
  }

  Future<void> removeDedicated(int i) async {
    if (i < 0 || i >= dedicated.length) return;
    pings.remove(dedicated[i].link);
    dedicated.removeAt(i);
    await _save();
    notifyListeners();
  }

  Future<void> dedicatedToTop(int i) async {
    if (i <= 0 || i >= dedicated.length) return;
    final s = dedicated.removeAt(i);
    dedicated.insert(0, s);
    await _save();
    notifyListeners();
  }

  Future<void> pingDedicated() async {
    await Future.wait(dedicated.map(pingServer));
  }

  // ───── پشتیبان‌گیری ─────
  String exportAll() => jsonEncode({
        'app': 'sameni_vpn',
        'v': 4,
        'settings': opt.toJson(),
        'dedicated':
            dedicated.map((e) => {'name': e.name, 'link': e.link}).toList(),
        'servers':
            servers.map((e) => {'name': e.name, 'link': e.link}).toList(),
        'custom_dns': customDns.map((e) => e.toJson()).toList(),
        'custom_sources': customSources,
        'selected_dns': selectedDnsId,
        'apply_dns_vpn': applyDnsOnVpn,
        'xray_profiles': xrayProfiles.map((e) => e.toJson()).toList(),
        'active_xray_profile': activeXrayProfileId,
      });

  Future<String?> importAll(String text) async {
    try {
      final j = jsonDecode(text.trim());
      if (j is! Map || j['app'] != 'sameni_vpn') {
        return 'این فایل پشتیبان SAMENI VPN نیست';
      }
      List<ServerItem> items(dynamic l) => (l as List? ?? [])
          .map((e) => ServerItem(e['name'].toString(), e['link'].toString()))
          .toList();
      if (j['settings'] is Map) {
        opt.applyJson(Map<String, dynamic>.from(j['settings']));
      }
      if (j['dedicated'] != null) {
        for (final s in items(j['dedicated'])) {
          if (!dedicated.any((x) => x.link == s.link)) dedicated.add(s);
        }
      }
      if (j['servers'] != null) {
        for (final s in items(j['servers'])) {
          if (!servers.any((x) => x.link == s.link)) servers.add(s);
        }
      }
      if (j['custom_dns'] is List) {
        for (final e in j['custom_dns']) {
          final d = DnsPreset.fromJson(Map<String, dynamic>.from(e));
          if (!customDns.any((x) => x.id == d.id)) customDns.add(d);
        }
      }
      if (j['custom_sources'] is List) {
        for (final u in List<String>.from(j['custom_sources'])) {
          if (!customSources.contains(u)) customSources.add(u);
        }
      }
      if (j['xray_profiles'] is List) {
        for (final e in j['xray_profiles']) {
          if (e is! Map) continue;
          final xp = XrayProfile.fromJson(Map<String, dynamic>.from(e));
          if (parseProfileJson(xp.json).error == null &&
              !xrayProfiles.any((x) => x.id == xp.id)) {
            xrayProfiles.add(xp);
          }
        }
      }
      if (j['active_xray_profile'] is String &&
          xrayProfiles.any((x) => x.id == j['active_xray_profile'])) {
        activeXrayProfileId = j['active_xray_profile'];
      }
      if (j['selected_dns'] is String) selectedDnsId = j['selected_dns'];
      if (j['apply_dns_vpn'] is bool) applyDnsOnVpn = j['apply_dns_vpn'];
      if (selectedServer < 0 && servers.isNotEmpty) selectedServer = 0;
      await _save();
      _restartWatchdog();
      notifyListeners();
      return null;
    } catch (_) {
      return 'فایل پشتیبان معتبر نیست';
    }
  }

  Future<void> clearServers() async {
    servers.clear();
    selectedServer = -1;
    pings.removeWhere((k, v) => !dedicated.any((d) => d.link == k));
    await _save();
    notifyListeners();
  }

  // ───── سرورها ─────
  Future<int> addServers(String text) async {
    if (isJsonLink(text)) return _addJsonServer(text.trim(), servers, 'سرور');
    int added = 0;
    final lines = text
        .split(RegExp(r'[\r\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty);
    for (final l in lines) {
      if (servers.any((s) => s.link == l)) continue;
      try {
        final p = FlutterV2ray.parseFromURL(l);
        final name = (p.remark.isEmpty) ? 'سرور ${servers.length + 1}' : p.remark;
        servers.add(ServerItem(name, l));
        added++;
      } catch (_) {}
    }
    if (added > 0 && selectedServer < 0) selectedServer = 0;
    await _save();
    notifyListeners();
    return added;
  }

  Future<void> removeServer(int i) async {
    if (i < 0 || i >= servers.length) return;
    servers.removeAt(i);
    if (servers.isEmpty) {
      selectedServer = -1;
    } else if (selectedServer == i) {
      selectedServer = 0;
    } else if (selectedServer > i) {
      selectedServer--;
    }
    notifyListeners();
    await _save();
  }

  Future<void> selectServer(int i) async {
    selectedServer = i;
    await _save();
    notifyListeners();
  }

  Future<void> pingServer(ServerItem s) async {
    pings[s.link] = -2;
    notifyListeners();
    try {
      final cfg = _fullConfigOf(s.link);
      final d = await v2ray
          .getServerDelay(config: cfg)
          .timeout(const Duration(seconds: 10));
      pings[s.link] = d;
    } catch (_) {
      pings[s.link] = -1;
    }
    notifyListeners();
  }

  Future<void> pingAll() async {
    await Future.wait(servers.map(pingServer));
  }

  bool get hasFailed => pings.values.any((v) => v == -1);

  Future<void> removeFailed() async {
    final keep = currentServer?.link;
    servers.removeWhere((s) => pings[s.link] == -1);
    pings.removeWhere((k, v) => v == -1);
    if (servers.isEmpty) {
      selectedServer = -1;
    } else {
      final idx = keep == null ? -1 : servers.indexWhere((s) => s.link == keep);
      selectedServer = idx >= 0 ? idx : 0;
    }
    await _save();
    notifyListeners();
  }

  // ───── پیدا کردن خودکار کانفیگ ─────
  // آینهٔ jsDelivr برای وقتی که raw.githubusercontent.com فیلتر یا کند است
  String? _mirrorUrl(String url) {
    final m = RegExp(
            r'^https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/(?:refs/heads/)?([^/]+)/(.+)$')
        .firstMatch(url);
    if (m == null) return null;
    return 'https://cdn.jsdelivr.net/gh/${m[1]}/${m[2]}@${m[3]}/${m[4]}';
  }

  Future<String?> _fetch(String url) async {
    final r = await _fetchOne(url);
    if (r != null) return r;
    final mirror = _mirrorUrl(url);
    return mirror == null ? null : _fetchOne(mirror);
  }

  Future<String?> _fetchOne(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 12));
      req.headers.set('User-Agent', 'Mozilla/5.0');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      final bytes = <int>[];
      await for (final chunk in res.timeout(const Duration(seconds: 20))) {
        bytes.addAll(chunk);
        if (bytes.length > 4 * 1024 * 1024) break;
      }
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  String _maybeDecode(String t) {
    final s = t.trim();
    if (s.contains('://')) return s;
    try {
      var b = s.replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/');
      b = b.padRight((b.length + 3) ~/ 4 * 4, '=');
      return utf8.decode(base64.decode(b), allowMalformed: true);
    } catch (_) {
      return s;
    }
  }

  List<String> _extractLinks(String text) {
    final decoded = _maybeDecode(text);
    return RegExp(r'(?:vmess|vless|trojan|ss|socks5?)://[^\s<>"]+')
        .allMatches(decoded)
        .map((m) => m.group(0)!.replaceFirst('socks5://', 'socks://'))
        .toList();
  }

  String _nameOf(String remark, String link) {
    var n = remark.trim();
    if (n.isEmpty) {
      n = '${link.split('://').first.toUpperCase()} ${Random().nextInt(9000) + 1000}';
    }
    return n.length > 38 ? n.substring(0, 38) : n;
  }

  void cancelFind() {
    _cancelFind = true;
    findStatus = 'در حال توقف...';
    notifyListeners();
  }

  String _quickRemark(String link) {
    try {
      if (link.startsWith('vmess://')) {
        var b = link.substring(8).replaceAll('-', '+').replaceAll('_', '/');
        b = b.padRight((b.length + 3) ~/ 4 * 4, '=');
        final j = jsonDecode(utf8.decode(base64.decode(b), allowMalformed: true));
        return (j['ps'] ?? '').toString();
      }
      final i = link.indexOf('#');
      if (i >= 0) return Uri.decodeComponent(link.substring(i + 1));
    } catch (_) {}
    return '';
  }

  MapEntry<String, int>? _hostPort(String link) {
    try {
      if (link.startsWith('vmess://')) {
        var b = link.substring(8).replaceAll('-', '+').replaceAll('_', '/');
        b = b.padRight((b.length + 3) ~/ 4 * 4, '=');
        final j = jsonDecode(utf8.decode(base64.decode(b), allowMalformed: true));
        final h = (j['add'] ?? '').toString();
        final p = int.tryParse((j['port'] ?? '').toString()) ?? 0;
        if (h.isNotEmpty && p > 0) return MapEntry(h, p);
        return null;
      }
      final u = Uri.parse(link);
      if (u.host.isNotEmpty && u.hasPort && u.port > 0) {
        return MapEntry(u.host, u.port);
      }
      if (link.startsWith('ss://')) {
        var body = link.substring(5);
        final hi = body.indexOf('#');
        if (hi >= 0) body = body.substring(0, hi);
        final qi = body.indexOf('?');
        if (qi >= 0) body = body.substring(0, qi);
        if (!body.contains('@')) {
          var b = body.replaceAll('-', '+').replaceAll('_', '/');
          b = b.padRight((b.length + 3) ~/ 4 * 4, '=');
          body = utf8.decode(base64.decode(b), allowMalformed: true);
        }
        final at = body.lastIndexOf('@');
        final hp = body.substring(at + 1);
        final ci = hp.lastIndexOf(':');
        final p = int.tryParse(hp.substring(ci + 1)) ?? 0;
        final h = hp.substring(0, ci);
        if (h.isNotEmpty && p > 0) return MapEntry(h, p);
      }
    } catch (_) {}
    return null;
  }

  Future<bool> _tcpAlive(String host, int port) async {
    try {
      final s = await Socket.connect(host, port,
          timeout: const Duration(seconds: 4));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> findServers() async {
    if (finding) return;
    finding = true;
    _cancelFind = false;
    findProgress = -1;
    pendingBad = [];
    findStatus = 'در حال دریافت لیست کانفیگ‌ها...';
    notifyListeners();
    try {
      final sources = [...kSources, ...customSources];
      final texts = await Future.wait(sources.map(_fetch));
      final existing = servers.map((s) => s.link).toSet();
      final rnd = Random();
      final seen = <String>{};
      final pool = <String>[];
      var okSources = 0;
      for (final t in texts) {
        if (t == null) continue;
        okSources++;
        final links = _extractLinks(t)
            .where((l) => !existing.contains(l) && seen.add(l))
            .toList()
          ..shuffle(rnd);
        pool.addAll(links.take(30));
      }
      if (pool.isEmpty) {
        findStatus = okSources == 0
            ? 'دریافت لیست ناموفق بود. اینترنت را بررسی کنید (یا با یک VPN دیگر وصل شوید).'
            : 'کانفیگ جدیدی پیدا نشد.';
        return;
      }
      pool.shuffle(rnd);
      final cand = pool.take(400).toList();

      // مرحله ۱: بررسی سریع دسترسی TCP
      final alive = <String>[];
      final unreachable = <String>[];
      final unknown = <String>[];
      var done = 0;
      for (var i = 0; i < cand.length && !_cancelFind; i += 40) {
        final chunk = cand.skip(i).take(40).toList();
        findStatus =
            'مرحله ۱ از ۲: بررسی دسترسی سرورها ($done از ${cand.length})';
        findProgress = done / cand.length * 0.5;
        notifyListeners();
        final res = await Future.wait(chunk.map((l) async {
          final hp = _hostPort(l);
          if (hp == null) return 2;
          final ok = await _tcpAlive(hp.key, hp.value);
          return ok ? 1 : 0;
        }));
        for (var k = 0; k < chunk.length; k++) {
          if (res[k] == 1) {
            alive.add(chunk[k]);
          } else if (res[k] == 0) {
            unreachable.add(chunk[k]);
          } else {
            unknown.add(chunk[k]);
          }
        }
        done += chunk.length;
      }

      // مرحله ۲: تست اتصال واقعی از داخل هستهٔ V2Ray
      final testList = [...alive, ...unknown].take(60).toList();
      final good = <MapEntry<ServerItem, int>>[];
      final failedTested = <String>[];
      var tested = 0;
      for (var i = 0;
          i < testList.length && !_cancelFind && good.length < 10;
          i += 6) {
        final chunk = testList.skip(i).take(6).toList();
        findStatus =
            'مرحله ۲ از ۲: تست اتصال واقعی ($tested از ${testList.length}) • ${good.length} سالم';
        findProgress = 0.5 + tested / testList.length * 0.5;
        notifyListeners();
        final res = await Future.wait(chunk.map((l) async {
          try {
            final p = FlutterV2ray.parseFromURL(l);
            final int d = await v2ray
                .getServerDelay(config: p.getFullConfiguration())
                .timeout(const Duration(seconds: 10));
            return (d > 0 && d < 3000) ? d : -1;
          } catch (_) {
            return -1;
          }
        }));
        for (var k = 0; k < chunk.length; k++) {
          if (res[k] > 0) {
            good.add(MapEntry(
                ServerItem(_nameOf(_quickRemark(chunk[k]), chunk[k]), chunk[k]),
                res[k]));
          } else {
            failedTested.add(chunk[k]);
          }
        }
        tested += chunk.length;
      }

      // سرورهای ناسالم: اول آن‌هایی که باز بودند ولی تست اتصال رد شدند، بعد بقیه
      final goodLinks = good.map((g) => g.key.link).toSet();
      final badLinks = <String>{
        ...failedTested,
        ...testList.skip(tested).where((l) => !goodLinks.contains(l)),
        ...unreachable,
      }.take(40).toList();
      pendingBad = badLinks
          .map((l) => ServerItem(_nameOf(_quickRemark(l), l), l))
          .toList();

      if (good.isNotEmpty) {
        good.sort((a, b) => a.value.compareTo(b.value));
        final startIdx = servers.length;
        for (final g in good) {
          servers.add(g.key);
          pings[g.key.link] = g.value;
        }
        if (!connected) selectedServer = startIdx; // سریع‌ترین
        await _save();
        findStatus =
            '${good.length} سرور سالم اضافه شد • سریع‌ترین: ${good.first.value} ms';
        if (pendingBad.isNotEmpty) {
          findStatus +=
              '\nهمچنین ${pendingBad.length} سرور ناسالم پیدا شد. اگر خواستید، اضافه‌شان کنید.';
        }
      } else if (_cancelFind) {
        findStatus = 'جستجو متوقف شد.';
      } else {
        findStatus = pendingBad.isEmpty
            ? 'سرور سالمی پیدا نشد. دوباره تلاش کنید.'
            : 'سرور سالمی پیدا نشد، ولی ${pendingBad.length} سرور ناسالم پیدا شد. می‌خواهید اضافه شوند تا خودتان امتحان کنید؟';
      }
    } catch (_) {
      findStatus = 'خطا در جستجو. دوباره تلاش کنید.';
    } finally {
      finding = false;
      findProgress = -1;
      notifyListeners();
    }
  }

  Future<void> addPendingBad() async {
    if (pendingBad.isEmpty) return;
    final n = pendingBad.length;
    for (final s in pendingBad) {
      servers.add(s);
      pings[s.link] = -1;
    }
    if (selectedServer < 0 && servers.isNotEmpty) selectedServer = 0;
    pendingBad = [];
    await _save();
    findStatus = '$n سرور ناسالم اضافه شد. می‌توانید دستی امتحانشان کنید.';
    notifyListeners();
  }

  void dismissPendingBad() {
    pendingBad = [];
    notifyListeners();
  }

  Future<String?> addSource(String url) async {
    final u = url.trim();
    if (!(u.startsWith('http://') || u.startsWith('https://')) || u.contains(' ')) {
      return 'آدرس معتبر نیست (باید با https:// شروع شود)';
    }
    if (customSources.contains(u)) return 'این آدرس قبلاً اضافه شده';
    customSources.add(u);
    await _save();
    notifyListeners();
    return null;
  }

  Future<void> removeSource(String url) async {
    customSources.remove(url);
    await _save();
    notifyListeners();
  }

  // ───── DNS ─────
  Future<void> selectDns(String id) async {
    selectedDnsId = id;
    await _save();
    notifyListeners();
  }

  Future<String?> addCustomDns(String name, String p, String s) async {
    p = normalizeDigits(p);
    s = normalizeDigits(s);
    if (!validDns(p)) return 'DNS اصلی معتبر نیست (مثلاً 1.1.1.1)';
    if (s.isNotEmpty && !validDns(s)) return 'DNS دوم معتبر نیست';
    final id = 'custom_${DateTime.now().millisecondsSinceEpoch}';
    customDns.add(DnsPreset(
      id: id,
      name: name.trim().isEmpty ? 'DNS دلخواه ${customDns.length + 1}' : name.trim(),
      primary: p,
      secondary: s,
    ));
    selectedDnsId = id;
    await _save();
    notifyListeners();
    return null;
  }

  Future<void> removeCustomDns(String id) async {
    customDns.removeWhere((d) => d.id == id);
    if (selectedDnsId == id) selectedDnsId = 'auto';
    await _save();
    notifyListeners();
  }
}

// ───────────────────────── اپ ─────────────────────────
class SameniApp extends StatelessWidget {
  const SameniApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SAMENI VPN',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: kBg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: kAccent,
          brightness: Brightness.dark,
        ),
      ),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const Shell(),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final ctrl = AppController();
  int tab = 0;
  bool splashDone = false;
  Timer? _splashTimer;

  @override
  void initState() {
    super.initState();
    ctrl.init();
    _splashTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => splashDone = true);
    });
  }

  @override
  void dispose() {
    _splashTimer?.cancel();
    ctrl.dispose();
    super.dispose();
  }

  void toast(String m) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(m),
        behavior: SnackBarBehavior.floating,
      ));
  }

  Widget _page() {
    switch (tab) {
      case 0:
        return HomePage(
            c: ctrl, toast: toast, goTab: (i) => setState(() => tab = i));
      case 1:
        return ServersPage(c: ctrl, toast: toast);
      case 2:
        return DnsPage(c: ctrl, toast: toast);
      default:
        return SettingsPage(c: ctrl, toast: toast);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        final showSplash = !ctrl.ready || !splashDone;
        return Scaffold(
          body: Stack(
            children: [
              const Positioned.fill(child: AuroraBackground()),
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 700),
                  child: showSplash
                      ? const SplashScreen(key: ValueKey('splash'))
                      : SafeArea(
                          key: const ValueKey('main'),
                          child: Column(
                            children: [
                              Expanded(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 380),
                                  transitionBuilder: (child, anim) =>
                                      FadeTransition(
                                    opacity: anim,
                                    child: SlideTransition(
                                      position: Tween<Offset>(
                                              begin: const Offset(0.04, 0),
                                              end: Offset.zero)
                                          .animate(anim),
                                      child: child,
                                    ),
                                  ),
                                  child: KeyedSubtree(
                                      key: ValueKey(tab), child: _page()),
                                ),
                              ),
                              BottomBar(
                                  index: tab,
                                  onTap: (i) => setState(() => tab = i)),
                            ],
                          ),
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ───────────────────────── صفحهٔ تنظیمات ─────────────────────────
class _SwitchRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String sub;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Color color;
  const _SwitchRow({
    required this.icon,
    required this.title,
    required this.sub,
    required this.value,
    required this.onChanged,
    this.color = kAccent,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 20, color: value ? color : Colors.white38),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 14)),
                  if (sub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(sub,
                          style: const TextStyle(
                              fontSize: 11.5, color: Colors.white54)),
                    ),
                ],
              ),
            ),
            Switch(
              value: value,
              onChanged: onChanged,
              thumbColor: WidgetStateProperty.resolveWith(
                  (s) => s.contains(WidgetState.selected) ? Colors.black : Colors.white70),
              trackColor: WidgetStateProperty.resolveWith(
                  (s) => s.contains(WidgetState.selected) ? color : Colors.white12),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChipsRow<T> extends StatelessWidget {
  final String title;
  final String sub;
  final List<T> values;
  final List<String> labels;
  final T current;
  final ValueChanged<T> onPick;
  const _ChipsRow({
    required this.title,
    this.sub = '',
    required this.values,
    required this.labels,
    required this.current,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style:
                  const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          if (sub.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(sub,
                  style: const TextStyle(fontSize: 11.5, color: Colors.white54)),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: List.generate(values.length, (i) {
              final on = values[i] == current;
              return GestureDetector(
                onTap: () => onPick(values[i]),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: on ? kAccent.withValues(alpha: 0.18) : kBg,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: on ? kAccent : Colors.white12,
                        width: on ? 1.5 : 1),
                  ),
                  child: Text(labels[i],
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: on ? kAccent : Colors.white60)),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  final AppController c;
  final void Function(String) toast;
  const SettingsPage({super.key, required this.c, required this.toast});

  AppSettings get o => c.opt;

  Widget _section(
      int index, String title, IconData icon, Color color, List<Widget> kids,
      {Color? border}) {
    return Reveal(
      index: index,
      child: AppCard(
        border: border,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 20),
                const SizedBox(width: 8),
                Text(title,
                    style: const TextStyle(
                        fontSize: 15.5, fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 4),
            ...kids,
          ],
        ),
      ),
    );
  }

  Widget _divider() => const Divider(height: 8, color: Colors.white10);

  Widget _actionRow(IconData icon, String title, String sub, VoidCallback onTap,
      {Color color = Colors.white70}) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: color == Colors.white70 ? Colors.white : color)),
                  if (sub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(sub,
                          style: const TextStyle(
                              fontSize: 11.5, color: Colors.white54)),
                    ),
                ],
              ),
            ),
            const Icon(Icons.chevron_left, color: Colors.white38),
          ],
        ),
      ),
    );
  }

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        isDense: true,
        filled: true,
        fillColor: kBg,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none),
      );

  // ───── سرور اختصاصی ─────
  Widget _dedicatedCard(BuildContext context) {
    final list = c.dedicated;
    return _section(
      1,
      'سرور اختصاصی من',
      Icons.workspace_premium_rounded,
      kAccent2,
      [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            list.isEmpty
                ? 'سرور شخصی خودتان را اضافه کنید. با چند روش اتصال مختلف (Reality / gRPC / WS) روی یک سرور، روی هر اینترنتی یکی از آن‌ها وصل می‌شود.'
                : 'اپ بین این لینک‌ها خودش بهترین را انتخاب می‌کند و اگر قطع شد، به بعدی می‌رود.',
            style: const TextStyle(fontSize: 12, color: Colors.white54),
          ),
        ),
        ...List.generate(list.length, (i) {
          final s = list[i];
          final active = c.connected && c.activeLink == s.link;
          return Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            decoration: BoxDecoration(
              color: kBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: active ? kAccent : Colors.white10,
                  width: active ? 1.4 : 1),
            ),
            child: Row(
              children: [
                if (i == 0)
                  const Padding(
                    padding: EdgeInsets.only(left: 6),
                    child: Icon(Icons.star_rounded, size: 18, color: kWarn),
                  ),
                Expanded(
                  child: Text(s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 13.5)),
                ),
                pingPill(c, s.link),
                PopupMenuButton<String>(
                  color: kCard,
                  icon: const Icon(Icons.more_vert, size: 20, color: Colors.white54),
                  onSelected: (v) async {
                    if (v == 'top') await c.dedicatedToTop(i);
                    if (v == 'ping') await c.pingServer(s);
                    if (v == 'copy') {
                      await Clipboard.setData(ClipboardData(text: s.link));
                      toast('لینک کپی شد');
                    }
                    if (v == 'del') await c.removeDedicated(i);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'top', child: Text('اولویت اول')),
                    PopupMenuItem(value: 'ping', child: Text('تست سرعت')),
                    PopupMenuItem(value: 'copy', child: Text('کپی لینک')),
                    PopupMenuItem(
                        value: 'del',
                        child: Text('حذف', style: TextStyle(color: kDanger))),
                  ],
                ),
              ],
            ),
          );
        }),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: kAccent2, foregroundColor: Colors.white),
                onPressed: () => _addDedicatedDialog(context),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('افزودن'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: list.isEmpty
                    ? null
                    : () async {
                        toast('در حال تست سرورها...');
                        await c.pingDedicated();
                      },
                icon: const Icon(Icons.speed_rounded, size: 18),
                label: const Text('تست همه'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _divider(),
        _SwitchRow(
          icon: Icons.priority_high_rounded,
          title: 'اولویت با سرور اختصاصی',
          sub: 'همیشه اول سراغ سرور خودتان می‌رود',
          value: o.dedicatedFirst,
          color: kAccent2,
          onChanged: (v) => c.setOpt((s) => s.dedicatedFirst = v),
        ),
        _divider(),
        _actionRow(Icons.rocket_launch_rounded, 'ساخت سرور اختصاصی (راهنما)',
            'اسکریپت نصب یک‌مرحله‌ای روی VPS خودتان',
            () => _serverGuideDialog(context),
            color: kAccent),
      ],
      border: kAccent2.withValues(alpha: 0.55),
    );
  }

  void _addDedicatedDialog(BuildContext context) {
    final tc = TextEditingController();
    var loading = false;
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setS) => AlertDialog(
            backgroundColor: kCard,
            title: const Text('افزودن سرور اختصاصی'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                      'لینک‌ها را (هر کدام در یک خط) یا آدرس اشتراک https:// را وارد کنید.',
                      style: TextStyle(fontSize: 12, color: Colors.white54)),
                  const SizedBox(height: 10),
                  TextField(
                    controller: tc,
                    minLines: 4,
                    maxLines: 8,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontSize: 12),
                    decoration: _dec('vless://...\nvless://...\nیا کانفیگ کامل JSON ({ ... })'),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () async {
                      final d = await Clipboard.getData('text/plain');
                      if (d?.text != null) {
                        tc.text = d!.text!;
                        setS(() {});
                      }
                    },
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    label: const Text('چسباندن از کلیپ‌بورد'),
                  ),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: LinearProgressIndicator(color: kAccent2),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('بستن')),
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: kAccent2, foregroundColor: Colors.white),
                onPressed: loading
                    ? null
                    : () async {
                        setS(() => loading = true);
                        final n = await c.addDedicated(tc.text);
                        if (ctx.mounted) Navigator.pop(ctx);
                        toast(n > 0
                            ? '$n سرور اختصاصی اضافه شد${c.lastAddNote.isEmpty ? '' : '\n${c.lastAddNote}'}'
                            : (c.lastAddNote.isNotEmpty
                                ? c.lastAddNote
                                : 'لینک معتبری پیدا نشد'));
                        if (n > 0) c.pingDedicated();
                      },
                child: const Text('افزودن'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _serverGuideDialog(BuildContext context) {
    Widget step(String n, String t) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 11,
                backgroundColor: kAccent.withValues(alpha: 0.2),
                child: Text(n,
                    style: const TextStyle(
                        fontSize: 12,
                        color: kAccent,
                        fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(t,
                      style: const TextStyle(fontSize: 12.5, height: 1.5))),
            ],
          ),
        );
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: kCard,
          title: const Text('ساخت سرور اختصاصی'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                step('۱',
                    'یک VPS با اوبونتو ۲۲.۰۴ یا ۲۴.۰۴ بخرید (پیشنهاد: لوکیشن اروپا، IP تمیز و تازه، بدون نیاز به دامنه).'),
                step('۲', 'با SSH وارد سرور شوید و دستور nano setup.sh را بزنید.'),
                step('۳',
                    'دکمهٔ «کپی اسکریپت» را بزنید، در ترمینال پیست کنید، سپس Ctrl+O ، Enter ، Ctrl+X.'),
                step('۴', 'اجرا کنید:  bash setup.sh'),
                step('۵',
                    'لینک‌هایی که چاپ شد را کپی کنید و همین‌جا «افزودن» بزنید.'),
                const Divider(color: Colors.white12),
                const Text(
                    'اختیاری: اگر دامنه دارید (رکورد A به IP سرور)، با  bash setup.sh --domain نام‌دامنه  یک مسیر WS/TLS هم ساخته می‌شود که پشت CDN هم کار می‌کند.',
                    style: TextStyle(fontSize: 11.5, color: Colors.white54, height: 1.5)),
                const SizedBox(height: 6),
                const Text(
                    'پورت‌های 443 و 8443 (و 80 و 2096 برای دامنه) را در فایروال پنل VPS هم باز کنید.',
                    style: TextStyle(fontSize: 11.5, color: kWarn, height: 1.5)),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('بستن')),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: kAccent, foregroundColor: Colors.black),
              onPressed: () async {
                await Clipboard.setData(const ClipboardData(text: kServerScript));
                toast('اسکریپت کپی شد');
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('کپی اسکریپت'),
            ),
          ],
        ),
      ),
    );
  }

  // ───── بای‌پس برنامه‌ها ─────
  void _appsDialog(BuildContext context) {
    final tc = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setS) => AlertDialog(
            backgroundColor: kCard,
            title: const Text('برنامه‌های خارج از VPN'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                      'برنامه‌های این لیست مستقیم و بدون VPN کار می‌کنند (مثلاً بانک‌ها و اپ‌های ایرانی). نام پکیج را وارد کنید.',
                      style: TextStyle(fontSize: 12, color: Colors.white54)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: kBypassPresets.map((e) {
                      final on = o.bypassApps.contains(e.value);
                      return FilterChip(
                        label: Text(e.key, style: const TextStyle(fontSize: 12)),
                        selected: on,
                        onSelected: (v) async {
                          await c.setOpt((s) {
                            if (v) {
                              s.bypassApps.add(e.value);
                            } else {
                              s.bypassApps.remove(e.value);
                            }
                          }, network: true);
                          setS(() {});
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: tc,
                          textDirection: TextDirection.ltr,
                          decoration: _dec('com.example.app'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: kAccent,
                            foregroundColor: Colors.black),
                        onPressed: () async {
                          final p = tc.text.trim();
                          if (!RegExp(r'^[a-zA-Z][\w]*(\.[a-zA-Z_][\w]*)+$')
                              .hasMatch(p)) {
                            toast('نام پکیج معتبر نیست');
                            return;
                          }
                          if (!o.bypassApps.contains(p)) {
                            await c.setOpt((s) => s.bypassApps.add(p),
                                network: true);
                          }
                          tc.clear();
                          setS(() {});
                        },
                        child: const Text('افزودن'),
                      ),
                    ],
                  ),
                  ...o.bypassApps
                      .where((p) => !kBypassPresets.any((e) => e.value == p))
                      .map((p) => Row(
                            children: [
                              Expanded(
                                child: Text(p,
                                    textDirection: TextDirection.ltr,
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.white70)),
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline,
                                    color: kDanger, size: 20),
                                onPressed: () async {
                                  await c.setOpt(
                                      (s) => s.bypassApps.remove(p),
                                      network: true);
                                  setS(() {});
                                },
                              ),
                            ],
                          )),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('بستن')),
            ],
          ),
        ),
      ),
    );
  }

  // ───── پشتیبان و بازنشانی ─────
  void _importDialog(BuildContext context) {
    final tc = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setS) => AlertDialog(
            backgroundColor: kCard,
            title: const Text('بازیابی از پشتیبان'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: tc,
                  minLines: 4,
                  maxLines: 7,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontSize: 11.5),
                  decoration: _dec('{"app":"sameni_vpn", ...}'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final d = await Clipboard.getData('text/plain');
                    if (d?.text != null) {
                      tc.text = d!.text!;
                      setS(() {});
                    }
                  },
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                  label: const Text('چسباندن از کلیپ‌بورد'),
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('بستن')),
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: kAccent, foregroundColor: Colors.black),
                onPressed: () async {
                  final err = await c.importAll(tc.text);
                  if (ctx.mounted) Navigator.pop(ctx);
                  toast(err ?? 'بازیابی انجام شد');
                },
                child: const Text('بازیابی'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _confirm(BuildContext context, String title, String body,
      Future<void> Function() onYes) {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: kCard,
          title: Text(title),
          content: Text(body,
              style: const TextStyle(fontSize: 13, color: Colors.white70)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('انصراف')),
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: kDanger, foregroundColor: Colors.white),
              onPressed: () async {
                Navigator.pop(ctx);
                await onYes();
              },
              child: const Text('بله'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const fragLabels = ['خاموش', 'سبک', 'متوسط', 'قوی'];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        const PageTitle('تنظیمات',
            subtitle: 'اتصال هوشمند، سرور اختصاصی، مسیریابی و پشتیبان'),
        if (c.settingsDirty && c.connected)
          Reveal(
            child: AppCard(
              border: kWarn,
              child: Row(
                children: [
                  const Icon(Icons.info_outline, color: kWarn),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('تغییرات از اتصال بعدی اعمال می‌شود.',
                        style: TextStyle(fontSize: 12.5)),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: kWarn, foregroundColor: Colors.black),
                    onPressed: () async {
                      final e = await c.applyNow();
                      if (e != null) toast(e);
                    },
                    child: const Text('اعمال الان'),
                  ),
                ],
              ),
            ),
          ),
        _dedicatedCard(context),
        _section(2, 'اتصال هوشمند', Icons.bolt_rounded, kAccent, [
          _SwitchRow(
            icon: Icons.play_circle_outline_rounded,
            title: 'اتصال خودکار هنگام باز کردن برنامه',
            sub: 'با ورود به برنامه، خودش وصل می‌شود',
            value: o.autoConnect,
            onChanged: (v) => c.setOpt((s) => s.autoConnect = v),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.sync_rounded,
            title: 'اتصال مجدد خودکار',
            sub: 'اگر اتصال ناخواسته قطع شد، دوباره وصل می‌شود',
            value: o.autoReconnect,
            onChanged: (v) => c.setOpt((s) => s.autoReconnect = v),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.swap_horiz_rounded,
            title: 'تعویض خودکار سرور (Failover)',
            sub: 'اگر سرور جواب نداد، سرور بعدی را امتحان می‌کند',
            value: o.autoFailover,
            onChanged: (v) => c.setOpt((s) => s.autoFailover = v),
          ),
          _divider(),
          _ChipsRow<int>(
            title: 'پایش سلامت اتصال',
            sub: 'هر چند ثانیه سرور فعلی بررسی شود',
            values: const [0, 30, 45, 90, 180],
            labels: const ['خاموش', '۳۰ ثانیه', '۴۵ ثانیه', '۹۰ ثانیه', '۳ دقیقه'],
            current: o.watchdogSec,
            onPick: (v) => c.setOpt((s) => s.watchdogSec = v),
          ),
          _divider(),
          _ChipsRow<int>(
            title: 'مهلت اتصال به هر سرور',
            values: const [8, 15, 25, 40],
            labels: const ['۸ ثانیه', '۱۵ ثانیه', '۲۵ ثانیه', '۴۰ ثانیه'],
            current: o.connectTimeout,
            onPick: (v) => c.setOpt((s) => s.connectTimeout = v),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.travel_explore_rounded,
            title: 'جستجوی خودکار سرور رایگان',
            sub: 'وقتی هیچ سروری در برنامه نیست',
            value: o.autoFindWhenEmpty,
            onChanged: (v) => c.setOpt((s) => s.autoFindWhenEmpty = v),
          ),
        ]),
        _section(3, 'شبکه و مسیریابی', Icons.alt_route_rounded, kAccent2, [
          _SwitchRow(
            icon: Icons.lan_rounded,
            title: 'شبکهٔ داخلی بدون VPN',
            sub: 'دسترسی به مودم، چاپگر و کست (192.168.x.x)',
            value: o.bypassLan,
            color: kAccent2,
            onChanged: (v) => c.setOpt((s) => s.bypassLan = v, network: true),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.flag_rounded,
            title: 'سایت‌های ایرانی مستقیم',
            sub: 'دامنه‌های .ir و IPهای ایران بدون VPN (سرعت بیشتر)',
            value: o.iranDirect,
            color: kAccent2,
            onChanged: (v) => c.setOpt((s) => s.iranDirect = v, network: true),
          ),
          _divider(),
          _actionRow(
            Icons.apps_rounded,
            'برنامه‌های خارج از VPN',
            o.bypassApps.isEmpty
                ? 'هیچ برنامه‌ای انتخاب نشده'
                : '${o.bypassApps.length} برنامه',
            () => _appsDialog(context),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.block_rounded,
            title: 'مسدود کردن QUIC (UDP 443)',
            sub: 'وقتی یوتیوب/اینستاگرام کند یا قطع‌وصل است روشن کنید',
            value: o.blockQuic,
            color: kAccent2,
            onChanged: (v) => c.setOpt((s) => s.blockQuic = v, network: true),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.numbers_rounded,
            title: 'پشتیبانی از IPv6',
            sub: 'پیش‌فرض خاموش؛ برای جلوگیری از نشت و مشکل سازگاری',
            value: o.ipv6,
            color: kAccent2,
            onChanged: (v) => c.setOpt((s) => s.ipv6 = v, network: true),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.lan_outlined,
            title: 'حالت فقط پروکسی (بدون VPN سیستمی)',
            sub: 'فقط SOCKS محلی روی 127.0.0.1:10808 ؛ برای حالت‌های خاص',
            value: o.proxyOnly,
            color: kAccent2,
            onChanged: (v) => c.setOpt((s) => s.proxyOnly = v, network: true),
          ),
        ]),
        _section(4, 'عبور از فیلترینگ و سرعت', Icons.speed_rounded, kWarn, [
          _ChipsRow<int>(
            title: 'Fragment (ضد DPI)',
            sub: 'بسته‌های TLS را تکه‌تکه می‌فرستد؛ اگر اتصال برقرار نمی‌شد روشن کنید',
            values: const [0, 1, 2, 3],
            labels: fragLabels,
            current: o.fragmentLevel,
            onPick: (v) => c.setOpt((s) => s.fragmentLevel = v, network: true),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.merge_type_rounded,
            title: 'Mux (چند اتصال در یک کانال)',
            sub: 'روی سرورهای Vision/Reality اعمال نمی‌شود',
            value: o.mux,
            color: kWarn,
            onChanged: (v) => c.setOpt((s) => s.mux = v, network: true),
          ),
        ]),
        _section(5, 'پیشرفته', Icons.tune_rounded, Colors.white70, [
          _ChipsRow<String>(
            title: 'سطح لاگ هسته',
            values: const ['none', 'error', 'warning', 'info'],
            labels: const ['خاموش', 'خطا', 'هشدار', 'اطلاعات'],
            current: o.logLevel,
            onPick: (v) => c.setOpt((s) => s.logLevel = v, network: true),
          ),
          _divider(),
          _SwitchRow(
            icon: Icons.vibration_rounded,
            title: 'لرزش هنگام تغییر تنظیمات',
            sub: '',
            value: o.haptics,
            color: Colors.white70,
            onChanged: (v) => c.setOpt((s) => s.haptics = v),
          ),
        ]),
        _section(5, 'SAMENI Advanced DNS & Xray Profiles', Icons.tune_rounded,
            kAccent, [
          _actionRow(
              Icons.data_object_rounded,
              'پروفایل‌های Xray / DNS سفارشی',
              c.activeXrayProfile == null
                  ? 'پروفایلی فعال نیست'
                  : 'فعال: ${c.activeXrayProfile!.name}',
              () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => XrayProfilesPage(c: c, toast: toast)))),
        ]),
        _section(6, 'پشتیبان و بازنشانی', Icons.backup_rounded, kAccent, [
          _actionRow(Icons.upload_rounded, 'گرفتن پشتیبان (کپی در کلیپ‌بورد)',
              'تنظیمات، سرورها، DNS و اشتراک‌ها', () async {
            await Clipboard.setData(ClipboardData(text: c.exportAll()));
            toast('پشتیبان کپی شد. جای امنی ذخیره‌اش کنید.');
          }),
          _divider(),
          _actionRow(Icons.download_rounded, 'بازیابی از پشتیبان', '',
              () => _importDialog(context)),
          _divider(),
          _actionRow(Icons.cleaning_services_rounded, 'حذف سرورهای ناموفق',
              'فقط سرورهایی که تست‌شان ناموفق بوده', () async {
            if (!c.hasFailed) {
              toast('سرور ناموفقی وجود ندارد (اول سرورها را تست کنید)');
              return;
            }
            await c.removeFailed();
            toast('انجام شد');
          }),
          _divider(),
          _actionRow(Icons.delete_sweep_rounded, 'پاک کردن همهٔ سرورهای عمومی',
              'سرورهای اختصاصی حذف نمی‌شوند',
              () => _confirm(context, 'پاک کردن سرورها',
                  'همهٔ سرورهای لیست «سرورها» حذف شوند؟', () async {
                    await c.clearServers();
                    toast('پاک شد');
                  }),
              color: kDanger),
          _divider(),
          _actionRow(Icons.restart_alt_rounded, 'بازنشانی تنظیمات',
              'فقط تنظیمات؛ سرورها دست‌نخورده می‌مانند',
              () => _confirm(context, 'بازنشانی تنظیمات',
                  'همهٔ تنظیمات به حالت پیش‌فرض برگردد؟', () async {
                    await c.resetSettings();
                    toast('بازنشانی شد');
                  }),
              color: kDanger),
        ]),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Center(
            child: Text('SAMENI VPN • نسخهٔ ۴',
                style: TextStyle(fontSize: 11.5, color: Colors.white30)),
          ),
        ),
      ],
    );
  }
}

// ───────────────────────── نوار پایین ─────────────────────────
class BottomBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const BottomBar({super.key, required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) {
    const icons = [
      Icons.shield_outlined,
      Icons.dns_outlined,
      Icons.travel_explore_outlined,
      Icons.settings_outlined,
    ];
    const selIcons = [
      Icons.shield,
      Icons.dns,
      Icons.travel_explore,
      Icons.settings,
    ];
    const labels = ['خانه', 'سرورها', 'DNS', 'تنظیمات'];
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: kCard.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: Colors.white10),
        boxShadow: const [
          BoxShadow(color: Colors.black54, blurRadius: 20, offset: Offset(0, 8)),
        ],
      ),
      child: Row(
        children: List.generate(4, (i) {
          final on = i == index;
          return Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onTap(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 11),
                decoration: BoxDecoration(
                  color: on ? kAccent.withValues(alpha: 0.16) : Colors.transparent,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnimatedScale(
                      scale: on ? 1.15 : 1.0,
                      duration: const Duration(milliseconds: 320),
                      curve: Curves.easeOutBack,
                      child: Icon(on ? selIcons[i] : icons[i],
                          color: on ? kAccent : Colors.white54),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 320),
                      curve: Curves.easeOutCubic,
                      child: on
                          ? Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Text(labels[i],
                                  style: const TextStyle(
                                      color: kAccent,
                                      fontWeight: FontWeight.w800)),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

// ───────────────────────── پس‌زمینهٔ متحرک ─────────────────────────
class AuroraBackground extends StatefulWidget {
  const AuroraBackground({super.key});
  @override
  State<AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<AuroraBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 24))
        ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => CustomPaint(
          painter: _AuroraPainter(_c.value),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _Particle {
  final double x0, y0, r, o, v;
  const _Particle(this.x0, this.y0, this.r, this.o, this.v);
}

class _AuroraPainter extends CustomPainter {
  final double t;
  _AuroraPainter(this.t);

  static final List<_Particle> _ps = List.generate(34, (i) {
    final r = Random(i * 7 + 3);
    return _Particle(r.nextDouble(), r.nextDouble(), r.nextDouble() * 2.0 + 0.8,
        r.nextDouble() * 0.6 + 0.3, r.nextDouble());
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF101A38), kBg, Color(0xFF060914)],
        ).createShader(rect),
    );

    void blob(Offset c, double r, Color col, double op) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: [col.withValues(alpha: op), col.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    final a = t * 2 * pi;
    blob(Offset(size.width * (0.25 + 0.15 * sin(a)),
            size.height * (0.16 + 0.05 * cos(a))),
        size.width * 0.75, kAccent2, 0.30);
    blob(Offset(size.width * (0.85 + 0.08 * cos(a)),
            size.height * (0.5 + 0.08 * sin(a))),
        size.width * 0.7, kAccent, 0.18);
    blob(Offset(size.width * (0.3 + 0.12 * sin(a + 2)), size.height * 0.95),
        size.width * 0.7, const Color(0xFFC9A227), 0.16);

    for (final p in _ps) {
      final k = 1 + (p.v * 3).floor();
      final prog = (t * k + p.y0) % 1.0;
      final y = size.height * (1 - prog);
      final x = size.width * (p.x0 + 0.025 * sin(a * k + p.y0 * 6));
      final op = sin(prog * pi) * 0.55 * p.o;
      final col = p.v > 0.5 ? const Color(0xFFFFD86B) : kAccent;
      canvas.drawCircle(Offset(x, y), p.r, Paint()..color = col.withValues(alpha: op));
    }
  }

  @override
  bool shouldRepaint(covariant _AuroraPainter old) => old.t != t;
}

// ───────────────────────── ابزار انیمیشن و UI ─────────────────────────
class Reveal extends StatelessWidget {
  final int index;
  final Widget child;
  const Reveal({super.key, this.index = 0, required this.child});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: Duration(milliseconds: 380 + min(index, 12) * 70),
      curve: Curves.easeOutCubic,
      builder: (context, v, ch) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.translate(offset: Offset(0, 26 * (1 - v)), child: ch),
      ),
      child: child,
    );
  }
}

class AppCard extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final Color? border;
  const AppCard({super.key, required this.child, this.onTap, this.border});

  @override
  State<AppCard> createState() => _AppCardState();
}

class _AppCardState extends State<AppCard> {
  bool down = false;

  @override
  Widget build(BuildContext context) {
    final b = widget.border;
    return AnimatedScale(
      scale: down ? 0.975 : 1.0,
      duration: const Duration(milliseconds: 120),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: kCard.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: b ?? Colors.white10, width: b != null ? 1.6 : 1),
          boxShadow: b != null
              ? [BoxShadow(color: b.withValues(alpha: 0.22), blurRadius: 18)]
              : const [],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: widget.onTap,
            onHighlightChanged: (v) => setState(() => down = v),
            child: Padding(
                padding: const EdgeInsets.all(14), child: widget.child),
          ),
        ),
      ),
    );
  }
}

class PageTitle extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  const PageTitle(this.title,
      {super.key, this.subtitle, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 22, fontWeight: FontWeight.w800)),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(subtitle!,
                        style: const TextStyle(
                            fontSize: 12.5, color: Colors.white54)),
                  ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

class Pill extends StatelessWidget {
  final String text;
  final Color color;
  const Pill(this.text, this.color, {super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(text,
          style: TextStyle(
              fontSize: 11.5, color: color, fontWeight: FontWeight.w700)),
    );
  }
}

Widget pingPill(AppController c, String link) {
  final p = c.pings[link];
  if (p == null) return const SizedBox.shrink();
  if (p == -2) return const Pill('تست...', kWarn);
  if (p == -1) return const Pill('ناموفق', kDanger);
  return Pill('$p ms', p < 300 ? kAccent : kWarn);
}

class GlowLogo extends StatelessWidget {
  final double size;
  const GlowLogo({super.key, this.size = 48});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        boxShadow: [
          BoxShadow(color: kAccent.withValues(alpha: 0.35), blurRadius: 16),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.3),
        child: Image.asset(
          'assets/logo.png',
          fit: BoxFit.cover,
          errorBuilder: (c, e, s) =>
              const Icon(Icons.shield, color: kAccent, size: 32),
        ),
      ),
    );
  }
}

class GradientText extends StatelessWidget {
  final String text;
  final double size;
  final double spacing;
  const GradientText(this.text, {super.key, this.size = 20, this.spacing = 1.4});

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      shaderCallback: (r) => const LinearGradient(
        colors: [Color(0xFFFFD86B), Colors.white, Color(0xFF8FF3E6)],
      ).createShader(r),
      child: Text(text,
          style: TextStyle(
              fontSize: size,
              fontWeight: FontWeight.w900,
              letterSpacing: spacing,
              color: Colors.white)),
    );
  }
}

class RipplePainter extends CustomPainter {
  final double t;
  final Color color;
  RipplePainter(this.t, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    for (var i = 0; i < 3; i++) {
      final p = (t + i / 3) % 1.0;
      canvas.drawCircle(
        c,
        r * 0.55 + r * 0.45 * p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color.withValues(alpha: (1 - p) * 0.5),
      );
    }
  }

  @override
  bool shouldRepaint(covariant RipplePainter old) => old.t != t;
}

// ───────────────────────── صفحهٔ شروع (Splash) ─────────────────────────
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _in =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))
        ..forward();
  late final AnimationController _loop =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))
        ..repeat();

  @override
  void dispose() {
    _in.dispose();
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 280,
            height: 280,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedBuilder(
                  animation: _loop,
                  builder: (context, _) => CustomPaint(
                    size: const Size(280, 280),
                    painter: RipplePainter(_loop.value, kAccent),
                  ),
                ),
                ScaleTransition(
                  scale: CurvedAnimation(parent: _in, curve: Curves.elasticOut),
                  child: FadeTransition(
                    opacity: CurvedAnimation(
                        parent: _in, curve: const Interval(0, 0.5)),
                    child: const GlowLogo(size: 190),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          FadeTransition(
            opacity: CurvedAnimation(
                parent: _in, curve: const Interval(0.45, 1, curve: Curves.easeOut)),
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, 0.4), end: Offset.zero)
                  .animate(CurvedAnimation(
                      parent: _in,
                      curve: const Interval(0.45, 1, curve: Curves.easeOutCubic))),
              child: const Column(
                children: [
                  GradientText('SAMENI VPN', size: 30, spacing: 4),
                  SizedBox(height: 8),
                  Text('امنیت و آزادی در اینترنت',
                      style: TextStyle(fontSize: 13, color: Colors.white54)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 30),
          const SizedBox(
            width: 120,
            child: ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(4)),
              child: LinearProgressIndicator(
                minHeight: 3,
                color: kAccent,
                backgroundColor: Colors.white12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── دکمهٔ اتصال متحرک ─────────────────────────
class ConnectButton extends StatefulWidget {
  final int mode; // 0 قطع ، 1 در حال اتصال ، 2 متصل
  final Color color;
  final VoidCallback onTap;
  const ConnectButton(
      {super.key, required this.mode, required this.color, required this.onTap});

  @override
  State<ConnectButton> createState() => _ConnectButtonState();
}

class _ConnectButtonState extends State<ConnectButton>
    with TickerProviderStateMixin {
  late final AnimationController pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2800))
        ..repeat();
  late final AnimationController spin =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1300))
        ..repeat();
  bool down = false;

  @override
  void dispose() {
    pulse.dispose();
    spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color;
    final mode = widget.mode;
    return GestureDetector(
      onTapDown: (_) => setState(() => down = true),
      onTapUp: (_) => setState(() => down = false),
      onTapCancel: () => setState(() => down = false),
      onTap: widget.onTap,
      child: SizedBox(
        width: 280,
        height: 280,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: Listenable.merge([pulse, spin]),
              builder: (context, _) => CustomPaint(
                size: const Size(280, 280),
                painter: _ButtonPainter(c, pulse.value, spin.value, mode),
              ),
            ),
            AnimatedScale(
              scale: down ? 0.92 : 1.0,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 500),
                curve: Curves.easeOut,
                width: 176,
                height: 176,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                      colors: [c.withValues(alpha: 0.38), c.withValues(alpha: 0.08)]),
                  border: Border.all(color: c, width: 3),
                  boxShadow: [
                    BoxShadow(
                      color: c.withValues(alpha: mode == 2 ? 0.6 : 0.22),
                      blurRadius: mode == 2 ? 55 : 22,
                      spreadRadius: mode == 2 ? 6 : 0,
                    ),
                  ],
                ),
                child: Center(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 450),
                    transitionBuilder: (ch, a) => ScaleTransition(
                      scale: a,
                      child: RotationTransition(
                        turns: Tween<double>(begin: 0.75, end: 1).animate(a),
                        child: FadeTransition(opacity: a, child: ch),
                      ),
                    ),
                    child: Icon(
                      mode == 2
                          ? Icons.lock_rounded
                          : (mode == 1
                              ? Icons.sync_rounded
                              : Icons.power_settings_new_rounded),
                      key: ValueKey(mode),
                      size: 78,
                      color: c,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ButtonPainter extends CustomPainter {
  final Color color;
  final double pulse;
  final double spin;
  final int mode;
  _ButtonPainter(this.color, this.pulse, this.spin, this.mode);

  @override
  void paint(Canvas canvas, Size size) {
    final ctr = size.center(Offset.zero);
    final r = size.width / 2;
    if (mode == 2) {
      for (var i = 0; i < 3; i++) {
        final t = (pulse + i / 3) % 1.0;
        canvas.drawCircle(
          ctr,
          r * 0.64 + r * 0.36 * t,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2
            ..color = color.withValues(alpha: (1 - t) * 0.5),
        );
      }
    } else if (mode == 1) {
      final p1 = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..color = color;
      canvas.drawArc(Rect.fromCircle(center: ctr, radius: r * 0.74),
          spin * 2 * pi, pi * 0.9, false, p1);
      final p2 = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: 0.55);
      canvas.drawArc(Rect.fromCircle(center: ctr, radius: r * 0.84),
          -spin * 2 * pi * 1.4, pi * 0.55, false, p2);
    } else {
      canvas.drawCircle(
        ctr,
        r * 0.7 + sin(pulse * 2 * pi) * 4,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = Colors.white24,
      );
      canvas.drawCircle(
        ctr,
        r * 0.86 + sin(pulse * 2 * pi + 1) * 3,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white12,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ButtonPainter old) => true;
}

class SparkPainter extends CustomPainter {
  final List<int> data;
  final Color color;
  SparkPainter(this.data, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final mx = data.fold<int>(1, (a, b) => a > b ? a : b).toDouble();
    final n = data.length;
    final pts = <Offset>[
      for (var i = 0; i < n; i++)
        Offset(i / (n - 1) * size.width,
            size.height - (data[i] / mx) * (size.height - 6) - 3),
    ];
    final line = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < n; i++) {
      final mid = Offset((pts[i - 1].dx + pts[i].dx) / 2,
          (pts[i - 1].dy + pts[i].dy) / 2);
      line.quadraticBezierTo(pts[i - 1].dx, pts[i - 1].dy, mid.dx, mid.dy);
    }
    line.lineTo(pts.last.dx, pts.last.dy);
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.35), color.withValues(alpha: 0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant SparkPainter old) => true;
}

class AnimatedSpeed extends StatelessWidget {
  final int value;
  final TextStyle style;
  const AnimatedSpeed(this.value, {super.key, required this.style});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: value.toDouble()),
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOut,
      builder: (context, v, _) => Text('${fmtBytes(v.round())}/s', style: style),
    );
  }
}

// ───────────────────────── کارت پیدا کردن خودکار ─────────────────────────
void openSourcesDialog(
    BuildContext context, AppController c, void Function(String) toast) {
  final tc = TextEditingController();
  showDialog(
    context: context,
    builder: (ctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          backgroundColor: kCard,
          title: const Text('اشتراک دلخواه'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                    'آدرس یک لینک اشتراک (Subscription) را اضافه کنید تا موقع جستجوی خودکار، کانفیگ‌هایش هم بررسی شوند.',
                    style: TextStyle(fontSize: 12, color: Colors.white54)),
                const SizedBox(height: 12),
                TextField(
                  controller: tc,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    hintText: 'https://...',
                    isDense: true,
                    filled: true,
                    fillColor: kBg,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: kAccent, foregroundColor: Colors.black),
                  onPressed: () async {
                    final err = await c.addSource(tc.text);
                    if (err != null) {
                      toast(err);
                    } else {
                      tc.clear();
                      setS(() {});
                    }
                  },
                  child: const Text('افزودن'),
                ),
                if (c.customSources.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text('اشتراک‌های شما',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                  ...c.customSources.map((u) => Row(
                        children: [
                          Expanded(
                            child: Text(u,
                                textDirection: TextDirection.ltr,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 11.5, color: Colors.white70)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: kDanger, size: 20),
                            onPressed: () async {
                              await c.removeSource(u);
                              setS(() {});
                            },
                          ),
                        ],
                      )),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('بستن')),
          ],
        ),
      ),
    ),
  );
}

class FinderCard extends StatelessWidget {
  final AppController c;
  final void Function(String) toast;
  const FinderCard({super.key, required this.c, required this.toast});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      border: c.finding ? kAccent2 : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome, color: kAccent2),
              const SizedBox(width: 10),
              const Expanded(
                child: Text('پیدا کردن خودکار سرور',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: double.infinity,
              child: Text(
                  c.finding || c.findStatus.isNotEmpty
                      ? c.findStatus
                      : 'کانفیگ‌های رایگان از منابع عمومی دریافت و تست می‌شوند و سریع‌ترین‌ها اضافه می‌شوند.',
                  style: const TextStyle(
                      fontSize: 12.5, color: Colors.white60, height: 1.6)),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            child: c.finding
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: c.findProgress < 0 ? null : c.findProgress,
                        minHeight: 6,
                        color: kAccent2,
                        backgroundColor: Colors.white12,
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            child: (!c.finding && c.pendingBad.isNotEmpty)
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                                backgroundColor: kWarn,
                                foregroundColor: Colors.black),
                            onPressed: c.addPendingBad,
                            icon: const Icon(Icons.add_circle_outline),
                            label: Text(
                                'افزودن ناسالم‌ها (${c.pendingBad.length})'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                            onPressed: c.dismissPendingBad,
                            child: const Text('نه')),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: c.finding
                    ? OutlinedButton.icon(
                        onPressed: c.cancelFind,
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: const Text('توقف'),
                      )
                    : FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: kAccent2,
                            foregroundColor: Colors.white),
                        onPressed: c.findServers,
                        icon: const Icon(Icons.search),
                        label: const Text('شروع جستجو'),
                      ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: () => openSourcesDialog(context, c, toast),
                icon: const Icon(Icons.link, size: 18),
                label: const Text('اشتراک'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── صفحهٔ خانه ─────────────────────────
class HomePage extends StatelessWidget {
  final AppController c;
  final void Function(String) toast;
  final void Function(int) goTab;
  const HomePage(
      {super.key, required this.c, required this.toast, required this.goTab});

  Widget _stat(IconData icon, String title, int speed, String total,
      Color color) {
    return Expanded(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 4),
              Text(title,
                  style: const TextStyle(fontSize: 12, color: Colors.white54)),
            ],
          ),
          const SizedBox(height: 6),
          AnimatedSpeed(speed,
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          Text('مجموع: $total',
              style: const TextStyle(fontSize: 11, color: Colors.white38)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = c.status;
    final connected = c.connected;
    final connecting = c.connecting && !connected;
    final dnsOnly = c.dnsOnlyActive;
    final mode = connected ? 2 : (connecting ? 1 : 0);
    final color = connected
        ? (dnsOnly ? kAccent2 : kAccent)
        : (connecting ? kWarn : Colors.white54);
    final label = connected
        ? (dnsOnly ? 'DNS فعال است' : 'متصل شد')
        : (connecting ? 'در حال اتصال...' : 'قطع است');
    final subKey = connected ? 'dur' : (connecting ? 'wait' : 'tap');

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
      children: [
        Reveal(
          index: 0,
          child: Row(
            children: [
              const GlowLogo(size: 48),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GradientText('SAMENI VPN'),
                    SizedBox(height: 2),
                    Text('محافظ دیجیتال پارسی',
                        style: TextStyle(fontSize: 11.5, color: Colors.white38)),
                  ],
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 350),
                child: Pill(
                  connected ? (dnsOnly ? 'فقط DNS' : 'VPN فعال') : 'آماده',
                  color,
                  key: ValueKey('$connected$dnsOnly'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Reveal(
            index: 1,
            child: ConnectButton(
              mode: mode,
              color: color,
              onTap: () async {
                final err = await c.toggle();
                if (err != null) toast(err);
              },
            ),
          ),
        ),
        Center(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 380),
            transitionBuilder: (ch, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween<Offset>(
                        begin: const Offset(0, 0.4), end: Offset.zero)
                    .animate(a),
                child: ch,
              ),
            ),
            child: Text(label,
                key: ValueKey(label),
                style: TextStyle(
                    fontSize: 24, fontWeight: FontWeight.w900, color: color)),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: Text(
              connected
                  ? st.duration
                  : (connecting
                      ? (c.connectNote.isNotEmpty
                          ? c.connectNote
                          : 'لطفاً صبر کنید')
                      : 'برای اتصال ضربه بزنید'),
              key: ValueKey(subKey),
              style: const TextStyle(
                  fontSize: 16, color: Colors.white60, letterSpacing: 1.5),
            ),
          ),
        ),
        const SizedBox(height: 22),
        Reveal(
          index: 2,
          child: AppCard(
            child: Column(
              children: [
                Row(
                  children: [
                    _stat(Icons.arrow_downward_rounded, 'دانلود',
                        st.downloadSpeed, fmtBytes(st.download), kAccent),
                    Container(width: 1, height: 46, color: Colors.white12),
                    _stat(Icons.arrow_upward_rounded, 'آپلود', st.uploadSpeed,
                        fmtBytes(st.upload), kAccent2),
                  ],
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 450),
                  curve: Curves.easeOutCubic,
                  child: (connected && c.speedHistory.length > 1)
                      ? Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: SizedBox(
                            height: 56,
                            width: double.infinity,
                            child: CustomPaint(
                              painter:
                                  SparkPainter(List<int>.from(c.speedHistory), color),
                            ),
                          ),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
        ),
        if (c.servers.isEmpty || c.finding)
          Reveal(index: 3, child: FinderCard(c: c, toast: toast)),
        Reveal(
          index: 3,
          child: AppCard(
            child: Row(
              children: [
                Icon(Icons.dns_rounded,
                    color: c.dnsOnlyActive ? kAccent : Colors.white54),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('فقط DNS',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w800)),
                      Text(
                          c.dnsOnlyActive
                              ? 'فعال • ${c.currentDns.name}'
                              : (c.currentDns.primary.isEmpty
                                  ? 'Cloudflare (پیش‌فرض)'
                                  : c.currentDns.name),
                          style: const TextStyle(
                              fontSize: 12, color: Colors.white54)),
                    ],
                  ),
                ),
                FilledButton(
                  onPressed: () async {
                    final e = await c.toggleDnsOnly();
                    if (e != null) toast(e);
                  },
                  child: Text(c.dnsOnlyActive
                      ? 'قطع'
                      : (c.busy ? 'صبر کنید...' : 'فعال‌سازی')),
                ),
              ],
            ),
          ),
        ),
        Reveal(
          index: 3,
          child: AppCard(
            onTap: () => goTab(1),
            child: Row(
              children: [
                const Icon(Icons.dns_rounded, color: kAccent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('سرور',
                          style:
                              TextStyle(fontSize: 12, color: Colors.white54)),
                      const SizedBox(height: 2),
                      Text(
                          (c.connected ? c.activeServer?.name : null) ??
                              c.currentServer?.name ??
                              (c.dedicated.isNotEmpty
                                  ? c.dedicated.first.name
                                  : 'سروری انتخاب نشده'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15)),
                    ],
                  ),
                ),
                if (c.connected && c.activeIsDedicated)
                  const Padding(
                    padding: EdgeInsets.only(left: 6),
                    child: Pill('اختصاصی', kAccent2),
                  ),
                if (c.currentServer != null)
                  pingPill(c, c.currentServer!.link),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_left, color: Colors.white38),
              ],
            ),
          ),
        ),
        Reveal(
          index: 4,
          child: AppCard(
            onTap: () => goTab(2),
            child: Row(
              children: [
                const Icon(Icons.travel_explore, color: kAccent2),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('DNS',
                          style:
                              TextStyle(fontSize: 12, color: Colors.white54)),
                      const SizedBox(height: 2),
                      Text(c.currentDns.name,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15)),
                      Text(c.currentDns.label,
                          textDirection: TextDirection.ltr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11.5, color: Colors.white54)),
                    ],
                  ),
                ),
                if (c.currentDns.primary.isNotEmpty)
                  (dnsOnly && connected)
                      ? const Pill('فقط DNS', kAccent2)
                      : (c.applyDnsOnVpn
                          ? const Pill('روی اتصال', kAccent)
                          : const Pill('غیرفعال', Colors.white38)),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_left, color: Colors.white38),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ───────────────────────── صفحهٔ سرورها ─────────────────────────
class ServersPage extends StatelessWidget {
  final AppController c;
  final void Function(String) toast;
  const ServersPage({super.key, required this.c, required this.toast});

  void _openAdd(BuildContext context) {
    final tc = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('افزودن سرور',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text(
                  'لینک vmess / vless / trojan / ss را بچسبانید. چند لینک را در چند خط می‌توانید بگذارید.',
                  style: TextStyle(fontSize: 12, color: Colors.white54)),
              const SizedBox(height: 14),
              TextField(
                controller: tc,
                maxLines: 5,
                minLines: 3,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  hintText: 'vless://...',
                  filled: true,
                  fillColor: kBg,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final d = await Clipboard.getData('text/plain');
                        if (d?.text != null) tc.text = d!.text!;
                      },
                      icon: const Icon(Icons.paste),
                      label: const Text('چسباندن'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: kAccent,
                          foregroundColor: Colors.black),
                      onPressed: () async {
                        final n = await c.addServers(tc.text);
                        if (ctx.mounted) Navigator.pop(ctx);
                        toast(n > 0
                            ? '$n سرور اضافه شد'
                            : 'لینک معتبری پیدا نشد');
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('افزودن'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: kAccent,
        foregroundColor: Colors.black,
        onPressed: () => _openAdd(context),
        icon: const Icon(Icons.add),
        label: const Text('سرور جدید'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
        children: [
          Reveal(
            index: 0,
            child: PageTitle(
              'سرورها',
              subtitle: '${c.servers.length} سرور ذخیره شده',
              actions: [
                if (c.hasFailed)
                  TextButton.icon(
                    onPressed: c.removeFailed,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('حذف ناموفق‌ها'),
                  ),
                if (c.servers.isNotEmpty)
                  TextButton.icon(
                    onPressed: c.pingAll,
                    icon: const Icon(Icons.speed, size: 18),
                    label: const Text('تست همه'),
                  ),
              ],
            ),
          ),
          Reveal(index: 1, child: FinderCard(c: c, toast: toast)),
          if (c.servers.isEmpty)
            const Padding(
              padding: EdgeInsets.all(28),
              child: Text(
                  'هنوز سروری اضافه نکرده‌اید.\nجستجوی خودکار را بزنید یا دکمهٔ «سرور جدید».',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54, height: 1.8)),
            ),
          for (var i = 0; i < c.servers.length; i++)
            Reveal(
              index: i + 2,
              child: Dismissible(
                key: ValueKey(c.servers[i].link),
                background: Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: kDanger.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: const Icon(Icons.delete_outline, color: kDanger),
                ),
                secondaryBackground: Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: kDanger.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: const Icon(Icons.delete_outline, color: kDanger),
                ),
                onDismissed: (_) => c.removeServer(i),
                child: _serverTile(i),
              ),
            ),
        ],
      ),
    );
  }

  Widget _serverTile(int i) {
    final s = c.servers[i];
    final sel = i == c.selectedServer;
    return AppCard(
      border: sel ? kAccent : null,
      onTap: () => c.selectServer(i),
      child: Row(
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            transitionBuilder: (ch, a) => ScaleTransition(scale: a, child: ch),
            child: Icon(
              sel ? Icons.radio_button_checked : Icons.radio_button_off,
              key: ValueKey(sel),
              color: sel ? kAccent : Colors.white38,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 15)),
                const SizedBox(height: 2),
                Text(AppController.isJsonLink(s.link) ? 'JSON' : s.link.split('://').first.toUpperCase(),
                    style:
                        const TextStyle(fontSize: 11, color: Colors.white38)),
              ],
            ),
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: KeyedSubtree(
              key: ValueKey('${c.pings[s.link]}'),
              child: pingPill(c, s.link),
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'ping') c.pingServer(s);
              if (v == 'copy') {
                await Clipboard.setData(ClipboardData(text: s.link));
                toast('لینک کپی شد');
              }
              if (v == 'del') c.removeServer(i);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'ping', child: Text('تست پینگ')),
              PopupMenuItem(value: 'copy', child: Text('کپی لینک')),
              PopupMenuItem(value: 'del', child: Text('حذف')),
            ],
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── صفحهٔ DNS ─────────────────────────
class DnsPage extends StatefulWidget {
  final AppController c;
  final void Function(String) toast;
  const DnsPage({super.key, required this.c, required this.toast});

  @override
  State<DnsPage> createState() => _DnsPageState();
}

class _DnsPageState extends State<DnsPage> {
  final nameC = TextEditingController();
  final p1C = TextEditingController();
  final p2C = TextEditingController();

  @override
  void dispose() {
    nameC.dispose();
    p1C.dispose();
    p2C.dispose();
    super.dispose();
  }

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        isDense: true,
        filled: true,
        fillColor: kBg,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none),
      );

  Widget _tile(DnsPreset d, int index) {
    final c = widget.c;
    final sel = c.selectedDnsId == d.id;
    return Reveal(
      index: index,
      child: AppCard(
        border: sel ? kAccent : null,
        onTap: () {
          c.selectDns(d.id);
          if (c.connected) {
            widget.toast('برای اعمال DNS جدید، یک بار قطع و دوباره وصل شوید');
          }
        },
        child: Row(
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              transitionBuilder: (ch, a) =>
                  ScaleTransition(scale: a, child: ch),
              child: Icon(
                sel ? Icons.radio_button_checked : Icons.radio_button_off,
                key: ValueKey(sel),
                color: sel ? kAccent : Colors.white38,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(d.name,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15)),
                  const SizedBox(height: 2),
                  Text(d.label,
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11.5, color: Colors.white54)),
                ],
              ),
            ),
            if (!d.builtin)
              IconButton(
                icon: const Icon(Icons.delete_outline, color: kDanger),
                onPressed: () => c.removeCustomDns(d.id),
              ),
          ],
        ),
      ),
    );
  }

  Widget _checkMark(bool on) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutBack,
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: on ? kAccent : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: on ? kAccent : Colors.white38, width: 2),
        boxShadow: on
            ? [BoxShadow(color: kAccent.withValues(alpha: 0.45), blurRadius: 12)]
            : const [],
      ),
      child: AnimatedScale(
        scale: on ? 1 : 0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutBack,
        child: const Icon(Icons.check_rounded, color: Colors.black, size: 22),
      ),
    );
  }

  Widget _modeCard() {
    final c = widget.c;
    return AppCard(
      border: c.applyDnsOnVpn ? kAccent : null,
      onTap: () {
        c.setApplyDnsOnVpn(!c.applyDnsOnVpn);
        if (c.connected && !c.dnsOnlyActive) {
          widget.toast('برای اعمال تغییر، یک بار قطع و دوباره وصل شوید');
        }
      },
      child: Row(
        children: [
          _checkMark(c.applyDnsOnVpn),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('اعمال DNS روی اتصال VPN',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                SizedBox(height: 3),
                Text(
                    'با روشن بودن این تیک، DNS انتخابی هنگام اتصال به سرور هم استفاده می‌شود.',
                    style: TextStyle(
                        fontSize: 12, color: Colors.white54, height: 1.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _standaloneCard() {
    final c = widget.c;
    final active = c.connected && c.dnsOnlyActive;
    final starting = c.busy && c.dnsOnlyActive && !c.connected;
    final dns = c.currentDns;
    return AppCard(
      border: active ? kAccent2 : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 400),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: kAccent2.withValues(alpha: active ? 0.3 : 0.12),
                  boxShadow: active
                      ? [BoxShadow(color: kAccent2.withValues(alpha: 0.5), blurRadius: 18)]
                      : const [],
                ),
                child: const Icon(Icons.travel_explore, color: kAccent2),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('فقط DNS (بدون VPN)',
                        style: TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 15)),
                    SizedBox(height: 3),
                    Text(
                        'فقط DNS گوشی عوض می‌شود و ترافیک از سرور VPN عبور نمی‌کند.',
                        style: TextStyle(
                            fontSize: 12, color: Colors.white54, height: 1.5)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('DNS انتخاب‌شده: ',
                  style: TextStyle(fontSize: 12, color: Colors.white54)),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  child: Text(
                    dns.primary.isEmpty ? 'خودکار (ابتدا یکی را انتخاب کنید)' : dns.name,
                    key: ValueKey(dns.id),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: dns.primary.isEmpty ? kWarn : kAccent),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: active ? kDanger : kAccent2,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: starting
                  ? null
                  : () async {
                      final err = await c.toggleDnsOnly();
                      if (err != null) widget.toast(err);
                    },
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                transitionBuilder: (ch, a) =>
                    ScaleTransition(scale: a, child: ch),
                child: starting
                    ? const SizedBox(
                        key: ValueKey('load'),
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : Icon(active ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        key: ValueKey(active)),
              ),
              label: Text(starting
                  ? 'در حال فعال‌سازی...'
                  : (active ? 'قطع DNS' : 'فعال‌سازی فقط DNS')),
            ),
          ),
          if (active)
            TextButton.icon(
              onPressed: () async {
                widget.toast('در حال تست DNS...');
                widget.toast(await c.testDns());
              },
              icon: const Icon(Icons.speed_rounded, size: 18),
              label: const Text('تست پاسخ DNS'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    var i = 0;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Reveal(
          index: i++,
          child: const PageTitle('DNS',
              subtitle: 'اعمال روی اتصال VPN یا به‌صورت مستقل'),
        ),
        Reveal(index: i++, child: _modeCard()),
        Reveal(index: i++, child: _standaloneCard()),
        Reveal(
          index: i++,
          child: const Padding(
            padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: Text('DNS دلخواه خودتان',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ),
        ),
        Reveal(
          index: i++,
          child: AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(controller: nameC, decoration: _dec('نام (اختیاری)')),
                const SizedBox(height: 10),
                TextField(
                  controller: p1C,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.url,
                  decoration: _dec('DNS اصلی  مثلاً 1.1.1.1'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: p2C,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.url,
                  decoration: _dec('DNS دوم (اختیاری)  مثلاً 1.0.0.1'),
                ),
                const SizedBox(height: 6),
                const Text(
                    'آدرس IPv4، IPv6 یا لینک DoH (https://...) پذیرفته می‌شود.',
                    style: TextStyle(fontSize: 11.5, color: Colors.white38)),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                        backgroundColor: kAccent,
                        foregroundColor: Colors.black),
                    onPressed: () async {
                      final err =
                          await c.addCustomDns(nameC.text, p1C.text, p2C.text);
                      if (err != null) {
                        widget.toast(err);
                      } else {
                        nameC.clear();
                        p1C.clear();
                        p2C.clear();
                        if (context.mounted) FocusScope.of(context).unfocus();
                        widget.toast('DNS اضافه و انتخاب شد');
                      }
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('افزودن و انتخاب'),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (c.customDns.isNotEmpty) ...[
          Reveal(
            index: i++,
            child: const Padding(
              padding: EdgeInsets.fromLTRB(4, 8, 4, 8),
              child: Text('DNSهای شما',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            ),
          ),
          for (final d in c.customDns) _tile(d, i++),
        ],
        Reveal(
          index: i++,
          child: const Padding(
            padding: EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Text('DNSهای پیش‌فرض',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ),
        ),
        for (final d in kDefaultDns) _tile(d, i++),
      ],
    );
  }
}

// اسکریپت نصب سرور اختصاصی (برای دکمهٔ «کپی اسکریپت»)
const String kServerScript = r'''#!/usr/bin/env bash
# ============================================================================
#  SAMENI VPN — نصب سرور اختصاصی (Xray)
#  اوبونتو 20.04+ / دبیان 11+  (با دسترسی root)
#
#  استفاده:
#     bash sameni-server-setup.sh                      # حالت پایه (بدون دامنه)
#     bash sameni-server-setup.sh --domain vpn.me.com  # + اتصال WS/TLS (برای CDN)
#     bash sameni-server-setup.sh --sni www.cloudflare.com
#     bash sameni-server-setup.sh --uninstall
#
#  خروجی: چند لینک با روش‌های مختلف (Reality-TCP، Reality-gRPC، و در صورت
#  وجود دامنه WS+TLS). همه را در اپ، بخش «سرور اختصاصی» اضافه کنید؛ اپ
#  خودش سریع‌ترین/سالم‌ترین را انتخاب و در صورت قطع شدن جابه‌جا می‌شود.
# ============================================================================
set -euo pipefail

SNI="www.microsoft.com"
DOMAIN=""
EMAIL=""
UNINSTALL=0
REALITY_PORT=443
GRPC_PORT=8443
WS_PORT=2096
CONF_DIR=/usr/local/etc/xray
STATE="$CONF_DIR/sameni.env"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sni) SNI="${2:?}"; shift 2 ;;
    --domain) DOMAIN="${2:?}"; shift 2 ;;
    --email) EMAIL="${2:?}"; shift 2 ;;
    --uninstall) UNINSTALL=1; shift ;;
    *) echo "گزینهٔ ناشناخته: $1"; exit 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "این اسکریپت را با root اجرا کنید (sudo -i)."; exit 1; }

if [[ $UNINSTALL -eq 1 ]]; then
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge || true
  rm -f /root/sameni-links.txt "$STATE" /etc/sysctl.d/99-sameni-bbr.conf
  rm -rf /etc/systemd/system/xray.service.d
  systemctl daemon-reload || true
  echo "حذف شد."
  exit 0
fi

echo "▶ نصب پیش‌نیازها..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y >/dev/null
apt-get install -y curl jq openssl qrencode socat ca-certificates >/dev/null

echo "▶ فعال‌سازی BBR (سرعت بهتر)..."
cat >/etc/sysctl.d/99-sameni-bbr.conf <<'SYS'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
SYS
sysctl --system >/dev/null 2>&1 || true

echo "▶ نصب Xray..."
bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install >/dev/null
XRAY=/usr/local/bin/xray
[[ -x $XRAY ]] || { echo "نصب Xray ناموفق بود."; exit 1; }

# اگر قبلاً نصب شده، همان کلیدها حفظ می‌شود تا لینک‌ها عوض نشوند
if [[ -f $STATE ]]; then
  # shellcheck disable=SC1090
  source "$STATE"
fi
if [[ -z "${UUID:-}" || -z "${PRIV:-}" || -z "${PUB:-}" || -z "${SID:-}" ]]; then
  UUID=$($XRAY uuid)
  KEYS=$($XRAY x25519)
  PRIV=$(echo "$KEYS" | awk -F': *' 'tolower($1) ~ /private/ {print $2; exit}')
  PUB=$(echo "$KEYS"  | awk -F': *' 'tolower($1) ~ /public|password/ {print $2; exit}')
  SID=$(openssl rand -hex 8)
  [[ -n "$PRIV" && -n "$PUB" ]] || { echo "ساخت کلید ناموفق بود."; exit 1; }
  mkdir -p "$CONF_DIR"
  printf 'UUID=%s\nPRIV=%s\nPUB=%s\nSID=%s\n' "$UUID" "$PRIV" "$PUB" "$SID" >"$STATE"
  chmod 600 "$STATE"
fi

IP=$(curl -4 -fsS --max-time 10 https://api.ipify.org || curl -4 -fsS --max-time 10 https://ifconfig.me || true)
[[ -n "$IP" ]] || { echo "IP عمومی سرور پیدا نشد."; exit 1; }

# ---------- گواهی TLS (اختیاری، فقط با --domain) ----------
if [[ -n "$DOMAIN" ]]; then
  echo "▶ دریافت گواهی TLS برای $DOMAIN ..."
  RESOLVED=$(getent ahostsv4 "$DOMAIN" | awk 'NR==1{print $1}' || true)
  if [[ "$RESOLVED" != "$IP" ]]; then
    echo "⚠ رکورد A دامنه ($RESOLVED) با IP سرور ($IP) یکی نیست."
    echo "  اگر از Cloudflare با ابر نارنجی استفاده می‌کنید، موقتاً آن را خاکستری کنید و دوباره اجرا کنید."
    echo "  اتصال WS/TLS فعلاً ساخته نمی‌شود."
    DOMAIN=""
  else
    if [[ ! -x /root/.acme.sh/acme.sh ]]; then
      curl -fsSL https://get.acme.sh | sh -s email="${EMAIL:-admin@$DOMAIN}" >/dev/null
    fi
    ACME=/root/.acme.sh/acme.sh
    $ACME --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
    mkdir -p /etc/xray
    if $ACME --issue -d "$DOMAIN" --standalone --keylength ec-256 >/dev/null 2>&1 || [[ -d /root/.acme.sh/${DOMAIN}_ecc ]]; then
      $ACME --install-cert -d "$DOMAIN" --ecc \
        --fullchain-file /etc/xray/cert.pem --key-file /etc/xray/key.pem \
        --reloadcmd "chmod 644 /etc/xray/key.pem; systemctl restart xray || true" >/dev/null 2>&1
      chmod 644 /etc/xray/key.pem
    else
      echo "⚠ دریافت گواهی ناموفق بود (پورت 80 باز باشد). WS/TLS ساخته نمی‌شود."
      DOMAIN=""
    fi
  fi
fi

echo "▶ ساخت تنظیمات..."
jq -n --arg uuid "$UUID" --arg priv "$PRIV" --arg sid "$SID" --arg sni "$SNI" \
  --arg domain "$DOMAIN" \
  --argjson rp "$REALITY_PORT" --argjson gp "$GRPC_PORT" --argjson wp "$WS_PORT" '
  def sniff: {enabled:true, destOverride:["http","tls"]};
  def reality($net): {
    network:$net, security:"reality",
    realitySettings:{show:false, dest:($sni+":443"), xver:0,
      serverNames:[$sni], privateKey:$priv, shortIds:[$sid]}
  };
  {
    log:{loglevel:"warning"},
    inbounds: ([
      {tag:"reality-tcp", listen:"0.0.0.0", port:$rp, protocol:"vless",
       settings:{clients:[{id:$uuid, flow:"xtls-rprx-vision"}], decryption:"none"},
       streamSettings: reality("tcp"), sniffing: sniff},
      {tag:"reality-grpc", listen:"0.0.0.0", port:$gp, protocol:"vless",
       settings:{clients:[{id:$uuid}], decryption:"none"},
       streamSettings: (reality("grpc") + {grpcSettings:{serviceName:"sameni"}}),
       sniffing: sniff}
    ] + (if $domain != "" then [
      {tag:"ws-tls", listen:"0.0.0.0", port:$wp, protocol:"vless",
       settings:{clients:[{id:$uuid}], decryption:"none"},
       streamSettings:{network:"ws", security:"tls",
         tlsSettings:{alpn:["http/1.1"],
           certificates:[{certificateFile:"/etc/xray/cert.pem", keyFile:"/etc/xray/key.pem"}]},
         wsSettings:{path:"/sameni"}},
       sniffing: sniff}
    ] else [] end)),
    outbounds:[{tag:"direct", protocol:"freedom"}, {tag:"block", protocol:"blackhole"}],
    routing:{domainStrategy:"IPIfNonMatch", rules:[
      {type:"field", ip:["geoip:private"], outboundTag:"block"},
      {type:"field", protocol:["bittorrent"], outboundTag:"block"}
    ]}
  }' >"$CONF_DIR/config.json"

"$XRAY" run -test -config "$CONF_DIR/config.json" >/dev/null || {
  echo "تنظیمات معتبر نیست:"; "$XRAY" run -test -config "$CONF_DIR/config.json"; exit 1; }

# راه‌اندازی مجدد خودکار در صورت هر مشکلی
mkdir -p /etc/systemd/system/xray.service.d
cat >/etc/systemd/system/xray.service.d/override.conf <<'UNIT'
[Service]
Restart=always
RestartSec=3
LimitNOFILE=1048576
UNIT
systemctl daemon-reload
systemctl enable xray >/dev/null 2>&1
systemctl restart xray
sleep 2
systemctl is-active --quiet xray || { echo "Xray اجرا نشد:"; journalctl -u xray -n 20 --no-pager; exit 1; }

# فایروال سیستم (اگر ufw فعال باشد)
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow "$REALITY_PORT"/tcp >/dev/null
  ufw allow "$GRPC_PORT"/tcp >/dev/null
  [[ -n "$DOMAIN" ]] && ufw allow "$WS_PORT"/tcp >/dev/null && ufw allow 80/tcp >/dev/null
fi

# ---------- لینک‌ها ----------
L1="vless://$UUID@$IP:$REALITY_PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp&headerType=none#Sameni-Reality"
L2="vless://$UUID@$IP:$GRPC_PORT?encryption=none&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=grpc&serviceName=sameni&mode=gun#Sameni-gRPC"
{
  echo "$L1"
  echo "$L2"
  if [[ -n "$DOMAIN" ]]; then
    echo "vless://$UUID@$DOMAIN:$WS_PORT?encryption=none&security=tls&sni=$DOMAIN&fp=chrome&alpn=http%2F1.1&type=ws&host=$DOMAIN&path=%2Fsameni#Sameni-WS"
  fi
} >/root/sameni-links.txt

echo
echo "════════════════════════════════════════════════════"
echo " ✅ سرور آماده است. لینک‌ها (در /root/sameni-links.txt هم ذخیره شد):"
echo "════════════════════════════════════════════════════"
cat /root/sameni-links.txt
echo
qrencode -t ANSIUTF8 "$L1" || true
echo
echo "نکته: پورت‌های $REALITY_PORT و $GRPC_PORT (و 80/$WS_PORT برای دامنه) باید در فایروال پنل"
echo "سرویس‌دهندهٔ VPS هم باز باشند. همهٔ خط‌ها را کپی کنید و در اپ:"
echo "   تنظیمات ← سرور اختصاصی ← افزودن"
''';


// ───────────────────────── پروفایل‌های Xray / DNS سفارشی ─────────────────────────
class XrayProfilesPage extends StatelessWidget {
  final AppController c;
  final void Function(String) toast;
  const XrayProfilesPage({super.key, required this.c, required this.toast});

  void _edit(BuildContext context, XrayProfile? p) {
    final name = TextEditingController(text: p?.name ?? '');
    final json = TextEditingController(text: p?.json ?? '');
    String? err;
    var compat = p?.compat ?? false;
    List<Finding> found = [];
    showDialog(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setS) => AlertDialog(
          backgroundColor: kCard,
          title: Text(p == null ? 'پروفایل جدید' : 'ویرایش پروفایل'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'نام پروفایل'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: json,
                  maxLines: 10,
                  minLines: 6,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                      labelText: 'JSON (outbounds / routing / dns / inbounds)'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('سازگارسازی فایل geoip سفارشی',
                      style: TextStyle(fontSize: 13)),
                  subtitle: const Text(
                      'ext:…dat:private → geoip:private (فقط اگر فایل سفارشی را ندارید)',
                      style: TextStyle(fontSize: 11)),
                  value: compat,
                  onChanged: (v) => setS(() => compat = v),
                ),
                if (err != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(err!, style: const TextStyle(color: kDanger)),
                  ),
                for (final f in found)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${f.severity == Severity.error ? '✖' : f.severity == Severity.warning ? '⚠' : 'ℹ'} ${f.message}',
                      style: TextStyle(
                        fontSize: 12,
                        color: f.severity == Severity.error
                            ? kDanger
                            : f.severity == Severity.warning
                                ? kWarn
                                : Colors.white60,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final d = await Clipboard.getData('text/plain');
                if (d?.text != null) setS(() => json.text = d!.text!);
              },
              child: const Text('چسباندن'),
            ),
            TextButton(
              onPressed: () => setS(() {
                final r = parseProfileJson(json.text);
                err = r.error;
                found = r.error == null
                    ? c.checkXrayProfile(json.text, compat: compat)
                    : [];
              }),
              child: const Text('بررسی'),
            ),
            TextButton(
              onPressed: () async {
                final e = await c.saveXrayProfile(p?.id, name.text, json.text,
                    compat: compat);
                if (e != null) {
                  setS(() => err = e);
                } else {
                  if (dctx.mounted) Navigator.pop(dctx);
                  toast('ذخیره شد');
                }
              },
              child: const Text('ذخیره'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        backgroundColor: kBg,
        title: const Text('پروفایل‌های Xray / DNS'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_rounded),
            tooltip: 'افزودن',
            onPressed: () => _edit(context, null),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: c,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(14),
          children: [
            if (c.lastProfileNote.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(c.lastProfileNote,
                    style: const TextStyle(color: kWarn, fontSize: 12.5)),
              ),
            if (c.xrayProfiles.isEmpty)
              const Padding(
                padding: EdgeInsets.all(30),
                child: Center(
                  child: Text('هنوز پروفایلی ندارید. با «+» JSON را بچسبانید.',
                      style: TextStyle(color: Colors.white54)),
                ),
              ),
            for (final p in c.xrayProfiles)
              AppCard(
                border: p.id == c.activeXrayProfileId ? kAccent : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.name,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w800)),
                    Text(
                        p.isFull
                            ? 'کانفیگ کامل (قالب) — proxy جایگیر با سرور انتخابی جایگزین می‌شود'
                            : 'قطعه (ادغام در کانفیگ سرور)',
                        style: const TextStyle(
                            fontSize: 11.5, color: Colors.white54)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      children: [
                        TextButton(
                          onPressed: () => c.setActiveXrayProfile(p.id),
                          child: Text(p.id == c.activeXrayProfileId
                              ? 'غیرفعال کردن'
                              : 'فعال کردن'),
                        ),
                        TextButton(
                            onPressed: () => _edit(context, p),
                            child: const Text('ویرایش')),
                        TextButton(
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: p.json));
                            toast('کپی شد (خروجی)');
                          },
                          child: const Text('کپی / خروجی'),
                        ),
                        TextButton(
                          onPressed: () => c.deleteXrayProfile(p.id),
                          child: const Text('حذف',
                              style: TextStyle(color: kDanger)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
