import 'dart:convert';
import 'dart:io';

import '../lib/xray_profiles.dart';

int fails = 0;
void check(bool c, String m) {
  if (!c) {
    fails++;
    print('FAIL: $m');
  } else {
    print('ok: $m');
  }
}

const userProfile = r'''
{"outbounds":[
 {"protocol":"freedom","streamSettings":{"network":"tcp","sockopt":{"domainStrategy":"UseIP"}},"tag":"direct"},
 {"protocol":"blackhole","settings":{},"tag":"block"},
 {"protocol":"dns","tag":"dns-out"},
 {"protocol":"freedom","settings":{},"tag":"exit-node"}],
 "remarks":"sameni",
 "routing":{"domainStrategy":"AsIs","rules":[
 {"inboundTag":["exit-node-in"],"outboundTag":"exit-node","type":"field"},
 {"inboundTag":["socks"],"outboundTag":"dns-out","port":"53","type":"field"},
 {"network":"udp","outboundTag":"block","port":"443","type":"field"},
 {"domain":["geosite:phishing","geosite:malware"],"outboundTag":"block","type":"field"},
 {"network":"udp","outboundTag":"block","port":"3478-3479,5349-5350,19302-19309","type":"field"},
 {"domain":["geosite:google"],"outboundTag":"proxy","type":"field"},
 {"ip":["ext:geoip-only-cn-private.dat:private"],"outboundTag":"direct","type":"field"},
 {"domain":["geosite:private"],"outboundTag":"direct","type":"field"},
 {"domain":["domain:ir","geosite:category-ir"],"outboundTag":"direct","type":"field"},
 {"ip":["geoip:ir"],"outboundTag":"direct","type":"field"},
 {"inboundTag":["domestic-dns_2_0","domestic-dns_3_0"],"outboundTag":"direct","type":"field"},
 {"inboundTag":["dns-module"],"outboundTag":"proxy","type":"field"}]}}
''';

void main() {
  final base = {
    'inbounds': [
      {'tag': 'in_proxy', 'protocol': 'socks', 'port': 10808},
    ],
    'outbounds': [
      {'tag': 'proxy', 'protocol': 'vless', 'settings': {}},
      {'tag': 'direct', 'protocol': 'freedom'},
    ],
    'routing': {'rules': []},
  };
  final baseJson = jsonEncode(base);
  final p = parseProfileJson(userProfile);
  check(p.error == null, 'پروفایل کاربر JSON معتبر است');
  final r = XrayProfileMerger.merge(
    base,
    p.value!,
    availableDataFiles: {'geoip.dat', 'geosite.dat'},
  );
  check(jsonEncode(base) == baseJson, 'کانفیگ اصلی دست‌نخورده ماند');
  final outs = (r.config['outbounds'] as List).map((o) => o['tag']).toList();
  check(outs.toSet().length == outs.length, 'بدون تگ تکراری: $outs');
  check(
    outs.contains('dns-out') &&
        outs.contains('exit-node') &&
        outs.contains('block'),
    'dns-out/exit-node/block اضافه شدند',
  );
  final direct = (r.config['outbounds'] as List).firstWhere(
    (o) => o['tag'] == 'direct',
  );
  check(
    direct['protocol'] == 'freedom' && !direct.containsKey('streamSettings'),
    'direct اصلی حفظ شد (نسخهٔ پروفایل جایگزین نشد)',
  );
  check(
    r.findings.any((x) => x.code == 'tag_exists_kept_original'),
    'تداخل direct گزارش شد',
  );
  check(
    (r.config['routing']['rules'] as List).length == 12,
    '12 rule کاربر همگی حفظ شدند',
  );
  check(
    r.config['routing']['rules'][0]['inboundTag'][0] == 'exit-node-in',
    'ترتیب rule ها حفظ شد',
  );
  final missIn = r.findings
      .where((x) => x.code == 'missing_inbound')
      .map((x) => x.message)
      .join('|');
  for (final t in [
    'exit-node-in',
    'socks',
    'domestic-dns_2_0',
    'domestic-dns_3_0',
    'dns-module',
  ]) {
    check(missIn.contains('«$t»'), 'inbound گمشده گزارش شد: $t');
  }
  check(
    !r.findings.any((x) => x.code == 'missing_outbound'),
    'outboundTag=proxy موجود است (از کانفیگ اصلی)',
  );
  check(
    r.findings.any((x) => x.code == 'missing_ext_file'),
    'ext:geoip-only-cn-private.dat بدون فایل → خطا',
  );
  check(
    r.findings.any((x) => x.code == 'geosite_nonstandard'),
    'هشدار geosite غیراستاندارد',
  );
  check(!r.ok, 'نتیجه کلی: نامعتبر تا وقتی اینباندهای گمشده تعریف شوند');

  // بدون proxy
  final noProxy = XrayProfileMerger.merge({
    'outbounds': [],
    'inbounds': [],
  }, p.value!);
  check(
    noProxy.findings.any(
      (x) => x.code == 'missing_outbound' && x.message.contains('«proxy»'),
    ),
    'نبود proxy گزارش می‌شود و ساخته نمی‌شود',
  );
  check(
    !(noProxy.config['outbounds'] as List).any((o) => o['tag'] == 'proxy'),
    'proxy جعلی ساخته نشد',
  );

  // ادغام دوباره → بدون rule تکراری
  final again = XrayProfileMerger.merge(
    r.config,
    p.value!,
    availableDataFiles: {'geoip.dat'},
  );
  check(
    (again.config['routing']['rules'] as List).length == 12,
    'ادغام مجدد rule تکراری نمی‌سازد',
  );

  // redact
  final red = redact(
    '{"id":"9f1b2c3d-1111-2222-3333-444455556666","privateKey":"abc"} vless://x@y:1?z',
  );
  check(
    !red.contains('9f1b') && !red.contains('abc') && !red.contains('x@y'),
    'redact: $red',
  );
  check(parseProfileJson('{bad').error != null, 'JSON خراب خطا می‌دهد');
  check(parseProfileJson('[1]').error != null, 'ریشهٔ آرایه رد می‌شود');
  fullConfigTests();
  standaloneTests();
  print(fails == 0 ? 'ALL PASSED' : '$fails FAILED');
}

void fullConfigTests() {
  final full = parseProfileJson(
    File('test/fixtures/full_config.json').readAsStringSync(),
  );
  check(full.error == null, 'کانفیگ کامل پارس شد');
  check(
    XrayProfileMerger.isFullConfig(full.value!),
    'به‌عنوان کانفیگ کامل تشخیص داده شد',
  );
  check(
    XrayProfileMerger.isPlaceholderProxy(
      (full.value!['outbounds'] as List).first as Map,
    ),
    'proxy قالب جایگیر محلی است',
  );
  final base = {
    'inbounds': [
      {'tag': 'in_proxy', 'protocol': 'socks', 'port': 10808},
      {'tag': 'in_http', 'protocol': 'http', 'port': 10809},
    ],
    'outbounds': [
      {
        'tag': 'proxy',
        'protocol': 'vless',
        'settings': {'vnext': []},
        'streamSettings': {
          'sockopt': {'dialerProxy': 'fragment'},
        },
      },
      {'tag': 'fragment', 'protocol': 'freedom', 'settings': {}},
      {'tag': 'direct', 'protocol': 'freedom'},
    ],
    'routing': {'rules': []},
  };
  final baseJson = jsonEncode(base);
  final r = XrayProfileMerger.applyTemplate(
    base,
    full.value!,
    availableDataFiles: {'geoip.dat', 'geosite.dat'},
  );
  check(jsonEncode(base) == baseJson, 'قالب: کانفیگ پایه دست‌نخورده');
  final outs = r.config['outbounds'] as List;
  final proxy = outs.firstWhere((o) => o['tag'] == 'proxy');
  check(proxy['protocol'] == 'vless', 'proxy جایگیر با سرور واقعی عوض شد');
  check(outs.any((o) => o['tag'] == 'fragment'), 'fragment پایه منتقل شد');
  final tags = outs.map((o) => o['tag']).toList();
  check(tags.toSet().length == tags.length, 'تگ تکراری ندارد: $tags');
  check(
    (r.config['routing']['rules'] as List).length == 12,
    '12 rule قالب دست‌نخورده',
  );
  final ins = (r.config['inbounds'] as List).map((i) => i['tag']).toList();
  check(
    ins.contains('socks') &&
        ins.contains('exit-node-in') &&
        ins.contains('in_http'),
    'inboundها: $ins',
  );
  check(
    ins.indexOf('socks') > ins.indexOf('exit-node-in'),
    'socks اصلی بعد از exit-node-in است (پلاگین آخرین socks را برمی‌دارد): \$ins',
  );
  check(!ins.contains('in_proxy'), 'in_proxy هم‌پورت بود و کنار گذاشته شد');
  check(
    !r.findings.any((x) => x.code == 'missing_inbound'),
    'همهٔ inboundTagها (socks, exit-node-in, dns-module, domestic-dns) تعریف شده‌اند',
  );
  check(
    !r.findings.any((x) => x.code == 'missing_outbound'),
    'همهٔ outboundTagها تعریف شده',
  );
  check(
    r.findings.any((x) => x.code == 'multiple_socks_inbounds'),
    'هشدار دو socks',
  );
  check(
    r.errors.any((x) => x.code == 'missing_ext_file'),
    'بدون فایل ext → خطا (درست)',
  );
  final c = XrayProfileMerger.applyTemplate(
    base,
    full.value!,
    availableDataFiles: {'geoip.dat', 'geosite.dat'},
    geoCompat: true,
  );
  check(c.ok, 'با geoCompat بدون خطا: ${c.errors}');
  check(
    jsonEncode(c.config['routing']).contains('geoip:private'),
    'ext → geoip:private',
  );
  check(
    c.findings.any((x) => x.code == 'geo_compat_rewrite'),
    'بازنویسی با رضایت گزارش شد',
  );
  final none = XrayProfileMerger.applyTemplate(
    {'outbounds': [], 'inbounds': []},
    full.value!,
    availableDataFiles: {'geoip.dat', 'geosite.dat'},
  );
  check(
    none.findings.any((x) => x.code == 'no_base_proxy'),
    'بدون سرور واقعی → خطا، نه proxy جعلی',
  );
}

void standaloneTests() {
  final full = parseProfileJson(
    File('test/fixtures/full_config.json').readAsStringSync(),
  );
  final r = XrayProfileMerger.validateStandalone(
    full.value!,
    availableDataFiles: {'geoip.dat', 'geosite.dat'},
  );
  check(
    !r.findings.any(
      (x) => x.code == 'missing_outbound' || x.code == 'missing_inbound',
    ),
    'سرور JSON: همهٔ تگ‌ها تعریف شده',
  );
  check(
    r.errors.length == 1 && r.errors.first.code == 'missing_ext_file',
    'سرور JSON: فقط فایل ext گمشده خطاست: \${r.errors}',
  );
  final bad = XrayProfileMerger.validateStandalone({
    'outbounds': [
      {'tag': 'a', 'protocol': 'freedom'},
    ],
  });
  check(
    bad.errors.any((x) => x.code == 'no_socks_inbound'),
    'بدون socks inbound رد می‌شود',
  );
}
