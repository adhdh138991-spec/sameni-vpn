// SAMENI — موتور ادغام و اعتبارسنجی پروفایل‌های Xray (Dart خالص، بدون وابستگی به Flutter)
// قوانین: کانفیگ اصلی هرگز تغییر نمی‌کند؛ هیچ outbound/inbound ساختگی ساخته نمی‌شود؛
// قاعده‌های routing کاربر بدون حذف یا بازنویسی و با حفظ ترتیب اضافه می‌شوند.
import 'dart:convert';

enum Severity { error, warning, info }

class Finding {
  final Severity severity;
  final String code;
  final String message;
  const Finding(this.severity, this.code, this.message);
  @override
  String toString() => '[${severity.name}] $code: $message';
}

class MergeResult {
  final Map<String, dynamic> config;
  final List<Finding> findings;
  const MergeResult(this.config, this.findings);
  List<Finding> get errors =>
      findings.where((f) => f.severity == Severity.error).toList();
  bool get ok => errors.isEmpty;
}

class XrayProfileMerger {
  /// [availableDataFiles]: نام فایل‌های .dat که واقعاً در پوشهٔ asset موتور وجود دارند.
  /// [knownLocalInbounds]: تگ inboundهای ساخته‌شده توسط سرویس VPN اندروید (اگر مطمئن نیستید خالی بگذارید).
  static MergeResult merge(
    Map<String, dynamic> base,
    Map<String, dynamic> custom, {
    Set<String> availableDataFiles = const {},
  }) {
    final f = <Finding>[];
    // کپی عمیق: کانفیگ اصلی دست‌نخورده می‌ماند
    final out = jsonDecode(jsonEncode(base)) as Map<String, dynamic>;

    for (final k in custom.keys) {
      if (!const {
        'dns',
        'inbounds',
        'outbounds',
        'routing',
        'remarks',
        'log',
        'policy',
        'stats',
        'api',
      }.contains(k)) {
        f.add(
          Finding(
            Severity.warning,
            'unknown_key',
            'کلید «$k» در پروفایل شناخته‌شده نیست و نادیده گرفته شد',
          ),
        );
      }
    }
    if (custom.containsKey('remarks')) {
      f.add(
        const Finding(
          Severity.info,
          'remarks_ignored',
          '«remarks» فیلد Xray نیست (برچسب برنامه است) و وارد کانفیگ نهایی نشد',
        ),
      );
    }

    _mergeTagged(out, custom, 'outbounds', f);
    _mergeTagged(out, custom, 'inbounds', f);
    _mergeDns(out, custom, f);
    _mergeRouting(out, custom, f);
    _validateRefs(out, f);
    _validateDataFiles(out, availableDataFiles, f);
    return MergeResult(out, f);
  }

  static void _mergeTagged(
    Map<String, dynamic> out,
    Map<String, dynamic> custom,
    String key,
    List<Finding> f,
  ) {
    final add = custom[key];
    if (add == null) return;
    if (add is! List) {
      f.add(
        Finding(Severity.error, '${key}_not_list', '«$key» باید آرایه باشد'),
      );
      return;
    }
    final list = List<dynamic>.from((out[key] as List?) ?? []);
    final seen = <String>{
      for (final o in list)
        if (o is Map && o['tag'] != null) o['tag'].toString(),
    };
    final customSeen = <String>{};
    for (final o in add) {
      if (o is! Map) {
        f.add(
          Finding(
            Severity.error,
            '${key}_item_invalid',
            'عنصر نامعتبر در «$key» (باید آبجکت باشد)',
          ),
        );
        continue;
      }
      final tag = o['tag']?.toString();
      if (tag == null || tag.isEmpty) {
        f.add(
          Finding(
            Severity.error,
            '${key}_no_tag',
            'یکی از عناصر «$key» (protocol=${o['protocol']}) تگ ندارد',
          ),
        );
        continue;
      }
      if (!customSeen.add(tag)) {
        f.add(
          Finding(
            Severity.error,
            'dup_tag_in_profile',
            'تگ تکراری «$tag» داخل خود پروفایل در «$key»',
          ),
        );
        continue;
      }
      if (seen.contains(tag)) {
        f.add(
          Finding(
            Severity.warning,
            'tag_exists_kept_original',
            'تگ «$tag» در $key از قبل وجود دارد؛ نسخهٔ اصلی حفظ شد و نسخهٔ پروفایل اضافه نشد',
          ),
        );
        continue;
      }
      seen.add(tag);
      list.add(jsonDecode(jsonEncode(o)));
    }
    out[key] = list;
  }

  static void _mergeDns(
    Map<String, dynamic> out,
    Map<String, dynamic> custom,
    List<Finding> f,
  ) {
    final d = custom['dns'];
    if (d == null) return;
    if (d is! Map) {
      f.add(
        const Finding(
          Severity.error,
          'dns_not_object',
          '«dns» باید آبجکت باشد',
        ),
      );
      return;
    }
    final cur = Map<String, dynamic>.from((out['dns'] as Map?) ?? {});
    for (final e in d.entries) {
      final k = e.key.toString();
      if (k == 'servers' && cur['servers'] is List && e.value is List) {
        final servers = List<dynamic>.from(cur['servers'] as List);
        final have = servers.map(jsonEncode).toSet();
        for (final s in e.value as List) {
          if (have.add(jsonEncode(s))) servers.add(s);
        }
        cur['servers'] = servers;
      } else if (cur.containsKey(k) &&
          jsonEncode(cur[k]) != jsonEncode(e.value)) {
        f.add(
          Finding(
            Severity.warning,
            'dns_key_kept_original',
            'کلید dns.$k از قبل مقدار دیگری دارد؛ مقدار اصلی حفظ شد',
          ),
        );
      } else {
        cur[k] = e.value;
      }
    }
    out['dns'] = cur;
  }

  static void _mergeRouting(
    Map<String, dynamic> out,
    Map<String, dynamic> custom,
    List<Finding> f,
  ) {
    var r = custom['routing'];
    if (r == null) return;
    if (r is! Map) {
      f.add(
        const Finding(
          Severity.error,
          'routing_not_object',
          '«routing» باید آبجکت باشد',
        ),
      );
      return;
    }
    final cur = Map<String, dynamic>.from((out['routing'] as Map?) ?? {});
    final curRules = List<dynamic>.from((cur['rules'] as List?) ?? []);
    final have = curRules.map(_canon).toSet();
    final add = <dynamic>[];
    final rules = r['rules'];
    if (rules != null && rules is! List) {
      f.add(
        const Finding(
          Severity.error,
          'rules_not_list',
          '«routing.rules» باید آرایه باشد',
        ),
      );
    }
    for (final rule in (rules is List ? rules : const [])) {
      if (rule is! Map) {
        f.add(
          const Finding(Severity.error, 'rule_invalid', 'یک rule آبجکت نیست'),
        );
        continue;
      }
      if (rule['outboundTag'] == null && rule['balancerTag'] == null) {
        f.add(
          Finding(
            Severity.error,
            'rule_no_target',
            'rule بدون outboundTag/balancerTag: ${jsonEncode(rule)}',
          ),
        );
      }
      if (have.add(_canon(rule))) {
        add.add(jsonDecode(jsonEncode(rule)));
      } else {
        f.add(
          const Finding(
            Severity.info,
            'rule_duplicate_skipped',
            'یک rule کاملاً تکراری بود و دوباره اضافه نشد',
          ),
        );
      }
    }
    // ترتیب قاعده‌های کاربر حفظ می‌شود؛ قبل از قاعده‌های موجود قرار می‌گیرند
    cur['rules'] = [...add, ...curRules];
    if (r['domainStrategy'] != null) {
      if (cur['domainStrategy'] != null &&
          cur['domainStrategy'] != r['domainStrategy']) {
        f.add(
          Finding(
            Severity.warning,
            'domainStrategy_differs',
            'domainStrategy اصلی (${cur['domainStrategy']}) با پروفایل (${r['domainStrategy']}) فرق دارد؛ مقدار پروفایل اعمال شد',
          ),
        );
      }
      cur['domainStrategy'] = r['domainStrategy'];
    }
    for (final e in r.entries) {
      if (!const {'rules', 'domainStrategy'}.contains(e.key)) {
        cur.putIfAbsent(e.key.toString(), () => e.value);
      }
    }
    out['routing'] = cur;
  }

  static String _canon(dynamic v) {
    if (v is Map) {
      final k = v.keys.map((e) => e.toString()).toList()..sort();
      return '{${k.map((e) => '$e:${_canon(v[e])}').join(',')}}';
    }
    if (v is List) return '[${v.map(_canon).join(',')}]';
    return jsonEncode(v);
  }

  static void _validateRefs(Map<String, dynamic> cfg, List<Finding> f) {
    Set<String> tags(String k) => {
      for (final o in (cfg[k] as List? ?? const []))
        if (o is Map && o['tag'] != null) o['tag'].toString(),
    };
    final outs = tags('outbounds'), ins = tags('inbounds');
    final dnsTop = (cfg['dns'] as Map?)?['tag']?.toString();
    final dnsTags = {
      if (dnsTop != null) dnsTop,
      for (final s in ((cfg['dns'] as Map?)?['servers'] as List? ?? const []))
        if (s is Map && s['tag'] != null) s['tag'].toString(),
    };
    final balancers = {
      for (final b
          in ((cfg['routing'] as Map?)?['balancers'] as List? ?? const []))
        if (b is Map && b['tag'] != null) b['tag'].toString(),
    };
    for (final r in ((cfg['routing'] as Map?)?['rules'] as List? ?? const [])) {
      if (r is! Map) continue;
      final ot = r['outboundTag']?.toString();
      if (ot != null && !outs.contains(ot)) {
        f.add(
          Finding(
            Severity.error,
            'missing_outbound',
            'outboundTag «$ot» تعریف نشده است (ساخته نمی‌شود؛ باید خودتان اضافه کنید)',
          ),
        );
      }
      final bt = r['balancerTag']?.toString();
      if (bt != null && !balancers.contains(bt)) {
        f.add(
          Finding(
            Severity.error,
            'missing_balancer',
            'balancerTag «$bt» تعریف نشده است',
          ),
        );
      }
      for (final it in (r['inboundTag'] as List? ?? const [])) {
        final t = it.toString();
        if (!ins.contains(t) && !dnsTags.contains(t)) {
          f.add(
            Finding(
              Severity.error,
              'missing_inbound',
              'inboundTag «$t» نه در inboundها و نه در تگ سرورهای DNS یافت شد',
            ),
          );
        }
      }
    }
  }

  static void _validateDataFiles(
    Map<String, dynamic> cfg,
    Set<String> files,
    List<Finding> f,
  ) {
    final needGeoip = <String>{}, needGeosite = <String>{}, ext = <String>{};
    void scan(dynamic v) {
      if (v is String) {
        if (v.startsWith('geoip:')) needGeoip.add(v);
        if (v.startsWith('geosite:')) needGeosite.add(v);
        if (v.startsWith('ext:')) ext.add(v);
        if (v.startsWith('ext-ip:') || v.startsWith('ext-domain:')) ext.add(v);
      } else if (v is List) {
        v.forEach(scan);
      } else if (v is Map) {
        v.keys.forEach(scan);
        v.values.forEach(scan);
      }
    }

    scan((cfg['routing'] as Map?)?['rules']);
    scan(cfg['dns']);
    if (needGeoip.isNotEmpty && !files.contains('geoip.dat')) {
      f.add(
        const Finding(
          Severity.error,
          'missing_geoip',
          'قاعده‌ها از geoip: استفاده می‌کنند ولی geoip.dat در دسترس نیست',
        ),
      );
    }
    if (needGeosite.isNotEmpty && !files.contains('geosite.dat')) {
      f.add(
        const Finding(
          Severity.error,
          'missing_geosite',
          'قاعده‌ها از geosite: استفاده می‌کنند ولی geosite.dat در دسترس نیست',
        ),
      );
    }
    for (final e in ext) {
      final parts = e.split(':');
      final name = parts.length >= 2 ? parts[1] : '';
      if (!files.contains(name)) {
        f.add(
          Finding(
            Severity.error,
            'missing_ext_file',
            'فایل «$name» برای «$e» در پوشهٔ asset موتور وجود ندارد؛ Xray هنگام استارت خطا می‌دهد',
          ),
        );
      } else {
        f.add(
          Finding(
            Severity.warning,
            'ext_tag_unverified',
            'فایل «$name» هست ولی وجود تگ داخل آن بدون خواندن فایل قابل تأیید نیست',
          ),
        );
      }
    }
    // geosite:category-ir و phishing/malware در geosite.dat رسمی v2fly نیستند
    const nonStd = [
      'geosite:category-ir',
      'geosite:phishing',
      'geosite:malware',
    ];
    final used = needGeosite.where(nonStd.contains).toList();
    if (used.isNotEmpty && files.contains('geosite.dat')) {
      f.add(
        Finding(
          Severity.warning,
          'geosite_nonstandard',
          'این تگ‌ها فقط در geosite.dat سفارشی (مثل Iran-v2ray-rules) هستند و ممکن است در فایل پیش‌فرض نباشند: ${used.join(', ')}',
        ),
      );
    }
    if (needGeoip.contains('geoip:ir') && files.contains('geoip.dat')) {
      f.add(
        const Finding(
          Severity.warning,
          'geoip_ir_unverified',
          'geoip:ir در geoip.dat رسمی هست یا نیست بسته به نسخهٔ فایل؛ قبل از استفاده تست شود',
        ),
      );
    }
  }

  /// آیا پروفایل یک کانفیگ کامل (قالب) است؟ inbound و outbound با تگ proxy دارد.
  static bool isFullConfig(Map<String, dynamic> t) {
    final ins = t['inbounds'], outs = t['outbounds'];
    return ins is List &&
        ins.isNotEmpty &&
        outs is List &&
        outs.any((o) => o is Map && o['tag'] == 'proxy');
  }

  /// proxy جایگیر: socks محلی (مثل خروجی v2rayNG) که سرور واقعی نیست
  static bool isPlaceholderProxy(Map o) {
    if (o['protocol'] != 'socks') return false;
    try {
      final a = ((o['settings'] as Map)['address'] ?? '').toString();
      return a == '127.0.0.1' || a == 'localhost';
    } catch (_) {
      return false;
    }
  }

  /// استفاده از کانفیگ کامل به‌عنوان قالب: inbound، dns، routing و outboundهای کمکی از قالب می‌آید.
  /// اگر proxy قالب جایگیر محلی باشد با proxy واقعی سرور انتخاب‌شده (از [base]) جایگزین می‌شود؛ چیزی ساخته نمی‌شود.
  /// [geoCompat]: فقط با رضایت کاربر ext:*.dat:private را به geoip:private استاندارد تبدیل می‌کند.
  static MergeResult applyTemplate(
    Map<String, dynamic> base,
    Map<String, dynamic> template, {
    Set<String> availableDataFiles = const {},
    bool geoCompat = false,
  }) {
    final f = <Finding>[];
    Map<String, dynamic> copy(Map m) =>
        jsonDecode(jsonEncode(m)) as Map<String, dynamic>;
    final out = copy(template)..remove('remarks');
    final outs = List<dynamic>.from(out['outbounds'] as List);
    final baseOuts = (base['outbounds'] as List? ?? const []);

    Map? baseProxy;
    for (final o in baseOuts) {
      if (o is Map && o['tag'] == 'proxy') baseProxy = o;
    }
    if (baseProxy == null) {
      for (final o in baseOuts) {
        if (o is Map &&
            !const ['freedom', 'blackhole', 'dns'].contains(o['protocol'])) {
          baseProxy = o;
          break;
        }
      }
    }

    final pi = outs.indexWhere((o) => o is Map && o['tag'] == 'proxy');
    if (pi >= 0 && isPlaceholderProxy(outs[pi] as Map)) {
      if (baseProxy == null) {
        f.add(
          const Finding(
            Severity.error,
            'no_base_proxy',
            'proxy قالب فقط جایگیر محلی (socks→127.0.0.1) است و سرور واقعی برای جایگزینی نیست؛ ابتدا یک سرور انتخاب کنید',
          ),
        );
      } else {
        outs[pi] = copy(baseProxy)..['tag'] = 'proxy';
        f.add(
          const Finding(
            Severity.info,
            'proxy_replaced',
            'proxy قالب جایگیر محلی بود؛ با سرور واقعی انتخاب‌شده جایگزین شد',
          ),
        );
      }
    }
    final tags = {
      for (final o in outs)
        if (o is Map && o['tag'] != null) o['tag'].toString(),
    };
    for (final o in baseOuts) {
      if (o is! Map || o['tag'] == null) continue;
      final t = o['tag'].toString();
      if (identical(o, baseProxy) || t == 'proxy') continue;
      if (tags.add(t)) outs.add(copy(o)); // مثل fragment
    }
    out['outbounds'] = outs;

    final ins = List<dynamic>.from(out['inbounds'] as List);
    final inTags = <String>{
      for (final i in ins)
        if (i is Map && i['tag'] != null) i['tag'].toString(),
    };
    final inPorts = <String>{
      for (final i in ins)
        if (i is Map) i['port'].toString(),
    };
    for (final i in (base['inbounds'] as List? ?? const [])) {
      if (i is! Map) continue;
      if (inTags.contains(i['tag']?.toString()) ||
          inPorts.contains(i['port'].toString())) {
        f.add(
          Finding(
            Severity.info,
            'base_inbound_skipped',
            'inbound پایه «${i['tag']}» (پورت ${i['port']}) با قالب هم‌پوشانی داشت؛ نسخهٔ قالب حفظ شد',
          ),
        );
      } else {
        ins.add(copy(i));
      }
    }
    out['inbounds'] = ins;
    final socks = ins
        .where((i) => i is Map && i['protocol'] == 'socks')
        .toList();
    if (socks.length > 1) {
      f.add(
        Finding(
          Severity.warning,
          'multiple_socks_inbounds',
          'قالب ${socks.length} inbound از نوع socks دارد؛ اگر پلاگین اندروید inbound اشتباه را برای tun2socks بردارد ترافیک مسیر نادرست می‌رود. حتماً روی گوشی تست شود',
        ),
      );
    }

    for (final k in ['log', 'policy', 'stats', 'api', 'dns']) {
      if (!out.containsKey(k) && base[k] != null) {
        out[k] = jsonDecode(jsonEncode(base[k]));
      }
    }

    final routing = Map<String, dynamic>.from((out['routing'] as Map?) ?? {});
    final rules = List<dynamic>.from((routing['rules'] as List?) ?? []);
    final have = rules.map(_canon).toSet();
    for (final r
        in ((base['routing'] as Map?)?['rules'] as List? ?? const [])) {
      if (r is! Map || !have.add(_canon(r))) continue;
      final ot = r['outboundTag']?.toString();
      final okOut = ot == null || tags.contains(ot);
      final okIn = (r['inboundTag'] as List? ?? const []).every(
        (t) => inTags.contains(t.toString()),
      );
      if (okOut && okIn) rules.add(copy(r));
    }
    routing['rules'] = rules;
    out['routing'] = routing;

    if (geoCompat) {
      var n = 0;
      dynamic fix(dynamic v) {
        if (v is String && RegExp(r'^ext:[^:]+\.dat:private$').hasMatch(v)) {
          n++;
          return 'geoip:private';
        }
        if (v is List) return v.map(fix).toList();
        if (v is Map) return v.map((k, x) => MapEntry(k, fix(x)));
        return v;
      }

      out['routing'] = fix(out['routing']);
      if (n > 0) {
        f.add(
          Finding(
            Severity.warning,
            'geo_compat_rewrite',
            'با اجازهٔ شما $n مورد ext:…:private به geoip:private استاندارد تبدیل شد',
          ),
        );
      }
    }

    orderInboundsForPlugin(out, f);
    f.addAll(findDuplicateTags(out));
    _validateRefs(out, f);
    _validateDataFiles(out, availableDataFiles, f);
    return MergeResult(out, f);
  }

  /// پلاگین اندروید «آخرین» inbound از نوع socks را برای tun2socks برمی‌دارد.
  /// inbound اصلی (همانی که dns-out به آن وابسته است، یا اولین socks) به انتها منتقل می‌شود.
  static void orderInboundsForPlugin(
    Map<String, dynamic> cfg,
    List<Finding> f,
  ) {
    final ins = List<dynamic>.from((cfg['inbounds'] as List?) ?? const []);
    final socksTags = <String>{
      for (final i in ins)
        if (i is Map && i['protocol'] == 'socks') '${i['tag']}',
    };
    if (socksTags.length < 2) return;
    String? mainTag;
    for (final r in ((cfg['routing'] as Map?)?['rules'] as List? ?? const [])) {
      if (r is Map && r['outboundTag'] == 'dns-out') {
        for (final t in (r['inboundTag'] as List? ?? const [])) {
          if (socksTags.contains('$t')) mainTag ??= '$t';
        }
      }
    }
    mainTag ??= ins
        .firstWhere((i) => i is Map && i['protocol'] == 'socks')['tag']
        ?.toString();
    final idx = ins.indexWhere((i) => i is Map && '${i['tag']}' == mainTag);
    if (idx < 0 || idx == ins.length - 1) return;
    final m = ins.removeAt(idx);
    ins.add(m);
    cfg['inbounds'] = ins;
    f.add(
      Finding(
        Severity.info,
        'main_socks_moved_last',
        'inbound اصلی «$mainTag» به انتهای لیست منتقل شد (پلاگین آخرین socks را برای tun2socks انتخاب می‌کند)',
      ),
    );
  }

  /// اعتبارسنجی یک کانفیگ کامل مستقل (سرور از نوع JSON)
  static MergeResult validateStandalone(
    Map<String, dynamic> cfg, {
    Set<String> availableDataFiles = const {},
  }) {
    final f = <Finding>[];
    final ins = cfg['inbounds'];
    if (ins is! List || !ins.any((i) => i is Map && i['protocol'] == 'socks')) {
      f.add(
        const Finding(
          Severity.error,
          'no_socks_inbound',
          'کانفیگ باید حداقل یک inbound از نوع socks داشته باشد (پلاگین اندروید به آن نیاز دارد)',
        ),
      );
    }
    final outs = cfg['outbounds'];
    if (outs is! List || outs.isEmpty) {
      f.add(
        const Finding(Severity.error, 'no_outbounds', 'outbounds خالی است'),
      );
    }
    f.addAll(findDuplicateTags(cfg));
    _validateRefs(cfg, f);
    _validateDataFiles(cfg, availableDataFiles, f);
    return MergeResult(cfg, f);
  }

  /// کنترل تگ‌های تکراری در یک کانفیگ کامل
  static List<Finding> findDuplicateTags(Map<String, dynamic> cfg) {
    final f = <Finding>[];
    for (final k in ['inbounds', 'outbounds']) {
      final seen = <String>{};
      for (final o in (cfg[k] as List? ?? const [])) {
        final t = o is Map ? o['tag']?.toString() : null;
        if (t != null && !seen.add(t)) {
          f.add(Finding(Severity.error, 'dup_tag', 'تگ تکراری «$t» در $k'));
        }
      }
    }
    return f;
  }
}

/// پاک‌سازی اطلاعات حساس برای لاگ و گزارش عیب‌یابی
String redact(String s) {
  var r = s.replaceAllMapped(
    RegExp(
      r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',
    ),
    (_) => '«UUID»',
  );
  r = r.replaceAllMapped(
    RegExp(
      r'"(privateKey|publicKey|password|id|shortId|psk|secretKey)"\s*:\s*"[^"]*"',
      caseSensitive: false,
    ),
    (m) => '"${m[1]}":"«redacted»"',
  );
  r = r.replaceAllMapped(
    RegExp(
      r'(vless|vmess|trojan|ss|hysteria2?|tuic)://[^\s"]+',
      caseSensitive: false,
    ),
    (m) => '${m[1]}://«redacted»',
  );
  return r;
}

/// اعتبارسنجی JSON ورودی کاربر با محدودیت اندازه
({Map<String, dynamic>? value, String? error}) parseProfileJson(
  String text, {
  int maxBytes = 512 * 1024,
}) {
  if (utf8.encode(text).length > maxBytes) {
    return (value: null, error: 'حجم JSON بیش از حد مجاز است');
  }
  try {
    final v = jsonDecode(text.trim());
    if (v is! Map) return (value: null, error: 'ریشهٔ JSON باید آبجکت باشد');
    return (value: Map<String, dynamic>.from(v), error: null);
  } on FormatException catch (e) {
    return (value: null, error: 'JSON نامعتبر: ${e.message}');
  }
}
