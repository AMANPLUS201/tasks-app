import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:device_calendar/device_calendar.dart' as dc;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

final plugin = FlutterLocalNotificationsPlugin();
final cal = dc.DeviceCalendarPlugin();
String? calId; // تقويم الموبايل اللي بنحفظ فيه
final bool android = Platform.isAndroid;
final bool windows = Platform.isWindows;

AndroidFlutterLocalNotificationsPlugin? get droid =>
    plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

NotificationDetails alarmDetails() => NotificationDetails(
      android: AndroidNotificationDetails('alarm_ch', 'تنبيهات المهام',
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.alarm,
          fullScreenIntent: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          playSound: true,
          enableVibration: true,
          autoCancel: false,
          visibility: NotificationVisibility.public,
          additionalFlags: Int32List.fromList([4])), // يكرر الصوت لحد ما تقفله
    );

class Item {
  int id, ts, pre, pri;
  String title;
  bool appt, done, fired;
  String? ev; // رقم الحدث في تقويم الموبايل
  bool imp; // اتستورد من تقويم الموبايل (متتزامنش تاني)
  String? cid; // مفتاح الحدث الأصلي عشان ميتكررش
  Item(this.id, this.title, this.ts, this.pre, this.pri, this.appt,
      {this.done = false, this.fired = false, this.ev, this.imp = false, this.cid});
  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'ts': ts, 'pre': pre, 'pri': pri, 'appt': appt, 'done': done, 'fired': fired, 'ev': ev, 'imp': imp, 'cid': cid};
  factory Item.fromJson(Map<String, dynamic> j) => Item(j['id'], j['title'], j['ts'], j['pre'], j['pri'], j['appt'], done: j['done'], fired: j['fired'], ev: j['ev'], imp: j['imp'] ?? false, cid: j['cid']);
  DateTime get at => DateTime.fromMillisecondsSinceEpoch(ts).subtract(Duration(minutes: pre));
  String get head => (appt ? 'موعد: ' : 'مهمة: ') + title;
  String get body => pre == 0 ? 'دلوقتي' : 'فاضل $pre دقيقة';
}

String hm(DateTime d) =>
    '${d.day}/${d.month}  ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// بترجع رسالة نتيجة. لو بدأت بـ ✔ يبقى التنبيه اتجدول، غير كده فيه مشكلة.
Future<String> schedule(Item i) async {
  if (!android) return '✔ تم الحفظ';
  try {
    await plugin.cancel(i.id);
    if (i.done) return '✔ تم';
    var when = i.at;
    final now = DateTime.now();
    if (when.isBefore(now)) {
      if (DateTime.fromMillisecondsSinceEpoch(i.ts).isAfter(now)) {
        // وقت التنبيه المبكر فات والميعاد لسه جاي: نبّه بعد ثواني
        when = now.add(const Duration(seconds: 3));
      } else {
        return 'الميعاد فات، مفيش تنبيه اتجدول';
      }
    }
    final exact = await droid?.canScheduleExactNotifications() ?? true;
    if (!exact) return 'مفيش إذن "المنبّهات والتذكيرات". افتح الإعدادات من فوق وفعّله';
    await plugin.zonedSchedule(
      i.id, i.head, i.body, tz.TZDateTime.from(when, tz.UTC), alarmDetails(),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
    );
    return '✔ التنبيه هيرن ${hm(when)}';
  } catch (e) {
    return 'خطأ في جدولة التنبيه: $e';
  }
}

// ---- مزامنة مع تقويم الموبايل (عشان Claude يقدر يشوف المهام والمواعيد) ----
Future<void> initCalendar() async {
  try {
    var ok = (await cal.hasPermissions()).data ?? false;
    if (!ok) ok = (await cal.requestPermissions()).data ?? false;
    if (!ok) return;
    final cals = (await cal.retrieveCalendars()).data ?? [];
    final w = cals.where((c) => c.isReadOnly != true).toList();
    if (w.isEmpty) return;
    calId = (w.firstWhere((c) => c.isDefault == true, orElse: () => w.first)).id;
  } catch (_) {}
}

Future<void> syncCalendar(Item i) async {
  if (!android || calId == null || i.imp) return;
  try {
    if (i.done) {
      if (i.ev != null) await cal.deleteEvent(calId, i.ev);
      i.ev = null;
      return;
    }
    final start = tz.TZDateTime.from(DateTime.fromMillisecondsSinceEpoch(i.ts), tz.UTC);
    final e = dc.Event(calId,
        eventId: i.ev,
        title: i.head,
        description: 'من تطبيق مهامي ومواعيدي',
        start: start,
        end: start.add(Duration(minutes: i.appt ? 60 : 30)),
        reminders: []); // المنبّه بيرن من التطبيق نفسه، فمش محتاجين تنبيه مكرر
    final res = await cal.createOrUpdateEvent(e);
    if (res?.data != null && res!.data!.isNotEmpty) i.ev = res.data;
  } catch (_) {}
}

Future<void> removeFromCalendar(Item i) async {
  if (!android || calId == null || i.ev == null) return;
  try { await cal.deleteEvent(calId, i.ev); } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (android) {
    tz.initializeTimeZones();
    await plugin.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
    await droid?.requestNotificationsPermission();
    await droid?.requestExactAlarmsPermission();
    await initCalendar();
  } else if (windows) {
    await localNotifier.setup(appName: 'مهامي ومواعيدي', shortcutPolicy: ShortcutPolicy.requireCreate);
  }
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'مهامي ومواعيدي',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        builder: (c, w) => Directionality(textDirection: TextDirection.rtl, child: w!),
        theme: ThemeData(colorSchemeSeed: const Color(0xFF0E7C7B), useMaterial3: true),
        darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF0E7C7B), brightness: Brightness.dark, useMaterial3: true),
        home: const Home(),
      );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool? notif, exact;
  String msg = '';

  @override
  void initState() { super.initState(); refresh(); }

  Future<void> refresh() async {
    if (android) {
      notif = await droid?.areNotificationsEnabled();
      exact = await droid?.canScheduleExactNotifications();
    }
    if (mounted) setState(() {});
  }

  String st(bool? v) => v == null ? 'غير معروف' : (v ? '✔ مفعّل' : '✖ مقفول');

  Future<void> run(Future<void> Function() f, String ok) async {
    try { await f(); msg = ok; } catch (e) { msg = 'خطأ: $e'; }
    await refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('الإعدادات والتجربة')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (!android) const Padding(padding: EdgeInsets.all(8), child: Text('الإعدادات دي خاصة بأندرويد.')),
        if (android) ...[
          Card(child: ListTile(
            title: const Text('الإشعارات'), subtitle: Text(st(notif)),
            trailing: FilledButton(onPressed: () => run(() async { await droid?.requestNotificationsPermission(); }, 'اتطلب الإذن'), child: const Text('تفعيل')),
          )),
          Card(child: ListTile(
            title: const Text('المنبّهات والتذكيرات'), subtitle: Text('${st(exact)}\nضروري عشان التنبيه يرن في ميعاده بالظبط'),
            isThreeLine: true,
            trailing: FilledButton(onPressed: () => run(() async { await droid?.requestExactAlarmsPermission(); }, 'اتطلب الإذن'), child: const Text('تفعيل')),
          )),
          Card(child: ListTile(
            title: const Text('تقويم الموبايل'), subtitle: Text(calId != null ? '✔ متوصّل' : '✖ مش متوصّل (محتاج إذن التقويم)'),
            trailing: FilledButton(onPressed: () => run(() async { await initCalendar(); }, 'اتطلب إذن التقويم'), child: const Text('تفعيل')),
          )),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: () => run(() => plugin.show(999, 'تجربة إشعار', 'لو شايف ده يبقى الإشعارات شغالة ✔', alarmDetails()), 'اتبعت إشعار دلوقتي'),
            child: const Text('جرّب إشعار دلوقتي'),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: () => run(() async {
              await plugin.zonedSchedule(998, 'تجربة منبّه', 'المنبّه المجدول شغال ✔',
                  tz.TZDateTime.now(tz.UTC).add(const Duration(seconds: 15)), alarmDetails(),
                  androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                  uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
            }, 'اتجدول منبّه بعد 15 ثانية. اقفل التطبيق من الشاشة اللي بتعرض التطبيقات المفتوحة واستنى'),
            child: const Text('جرّب منبّه بعد 15 ثانية (اقفل التطبيق)'),
          ),
          const SizedBox(height: 14),
          if (msg.isNotEmpty) Card(color: Theme.of(context).colorScheme.secondaryContainer, child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(msg))),
          const SizedBox(height: 14),
          const Text('لو المنبّه المجدول مرنش والتطبيق مقفول: افتح إعدادات الموبايل ← التطبيقات ← مهامي ومواعيدي ← البطارية، واختار "غير مقيّد". وتأكد إن الإشعارات مفتوحة للتطبيق.'),
        ],
      ]),
    );
  }
}

// ---------------- الاستيراد ----------------
String latin(String s) {
  const a = '٠١٢٣٤٥٦٧٨٩';
  var o = s;
  for (var i = 0; i < 10; i++) {
    o = o.replaceAll(a[i], '$i');
  }
  return o;
}

DateTime? mkDate(int y, int mo, int d) {
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final t = DateTime(y, mo, d);
  return t.month == mo ? t : null;
}

DateTime? pDate(String raw) {
  final s = latin(raw.trim());
  var m = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$').firstMatch(s);
  if (m != null) return mkDate(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$').firstMatch(s);
  if (m != null) return mkDate(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
  m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})$').firstMatch(s);
  if (m != null) return mkDate(DateTime.now().year, int.parse(m[2]!), int.parse(m[1]!));
  return null;
}

List<int>? pTime(String raw) {
  final s = latin(raw.trim()).toLowerCase();
  final m = RegExp(r'^(\d{1,2}):(\d{2})\s*(am|pm|ص|م)?$').firstMatch(s);
  if (m == null) return null;
  var h = int.parse(m[1]!);
  final mi = int.parse(m[2]!);
  final ap = m[3];
  if (mi > 59) return null;
  if (ap == 'pm' || ap == 'م') {
    if (h < 12) h += 12;
  } else if (ap == 'am' || ap == 'ص') {
    if (h == 12) h = 0;
  }
  if (h > 23) return null;
  return [h, mi];
}

List<String> splitRow(String line) {
  final out = <String>[];
  var cur = StringBuffer();
  var q = false;
  final sep = line.contains('\t')
      ? '\t'
      : (line.contains('|') ? '|' : ((line.contains(';') && !line.contains(',')) ? ';' : ','));
  for (final ch in line.split('')) {
    if (ch == '"') {
      q = !q;
    } else if (ch == sep && !q) {
      out.add(cur.toString().trim());
      cur = StringBuffer();
    } else {
      cur.write(ch);
    }
  }
  out.add(cur.toString().trim());
  return out;
}

class Parsed {
  final Item? item;
  final String? err;
  Parsed(this.item, this.err);
}

Parsed parseLine(String line, int n, int pre, int seed) {
  final f = splitRow(line).where((x) => x.isNotEmpty).toList();
  if (f.isEmpty) return Parsed(null, null);
  final title = f.first;
  DateTime? d;
  List<int>? t;
  var appt = false, pri = 2;
  for (final raw in f.skip(1)) {
    final x = latin(raw);
    final parts = x.split(RegExp(r'\s+'));
    if (parts.length == 2 && pDate(parts[0]) != null && pTime(parts[1]) != null) {
      d = pDate(parts[0]);
      t = pTime(parts[1]);
      continue;
    }
    if (pDate(x) != null) {
      d = pDate(x);
      continue;
    }
    if (pTime(x) != null) {
      t = pTime(x);
      continue;
    }
    final lx = x.toLowerCase();
    if (x.contains('عاجل') || lx == 'high') {
      pri = 3;
    } else if (x.contains('منخفض') || lx == 'low') {
      pri = 1;
    } else if (x.contains('عادي')) {
      pri = 2;
    } else if (x.contains('موعد')) {
      appt = true;
    }
  }
  final dd = d;
  if (dd == null) {
    // أول سطر من غير تاريخ بنعتبره عناوين أعمدة
    return Parsed(null, n == 1 ? null : 'سطر $n: مفيش تاريخ مفهوم ("$title")');
  }
  final tt = t ?? [9, 0];
  final when = DateTime(dd.year, dd.month, dd.day, tt[0], tt[1]);
  if (!when.isAfter(DateTime.now())) return Parsed(null, 'سطر $n: الميعاد فات ("$title")');
  final id = (DateTime.now().microsecondsSinceEpoch + seed) % 2147483647;
  return Parsed(Item(id, title, when.millisecondsSinceEpoch, pre, pri, appt), null);
}

Future<List<dc.Calendar>> listCalendars() async {
  try {
    var ok = (await cal.hasPermissions()).data ?? false;
    if (!ok) ok = (await cal.requestPermissions()).data ?? false;
    if (!ok) return [];
    return (await cal.retrieveCalendars()).data?.toList() ?? [];
  } catch (_) {
    return [];
  }
}

Future<String> importFromCalendar(List<Item> items, String calendarId, int pre) async {
  try {
    final now = DateTime.now();
    final res = await cal.retrieveEvents(
        calendarId, dc.RetrieveEventsParams(startDate: now, endDate: now.add(const Duration(days: 90))));
    final evs = res.data ?? [];
    var added = 0, failed = 0, n = 0;
    for (final e in evs) {
      final s = e.start;
      if (s == null) continue;
      if (e.description == 'من تطبيق مهامي ومواعيدي') continue;
      final start = (e.allDay ?? false)
          ? DateTime(s.year, s.month, s.day, 9)
          : DateTime.fromMillisecondsSinceEpoch(s.millisecondsSinceEpoch);
      if (!start.isAfter(now)) continue;
      final key = '${e.eventId}@${start.millisecondsSinceEpoch}';
      if (items.any((x) => x.cid == key)) continue;
      final id = (now.microsecondsSinceEpoch + (n++)) % 2147483647;
      final it = Item(id, e.title ?? 'بدون عنوان', start.millisecondsSinceEpoch, pre, 2, true, imp: true, cid: key);
      items.add(it);
      final r = await schedule(it);
      if (!r.startsWith('✔')) failed++;
      added++;
    }
    if (added == 0) return 'مفيش مواعيد جديدة في التقويم ده خلال 90 يوم.';
    return '✔ اتضاف $added موعد' + (failed > 0 ? '، و$failed منهم التنبيه ما اتجدولش' : '');
  } catch (e) {
    return 'خطأ في قراءة التقويم: $e';
  }
}

class ImportPage extends StatefulWidget {
  final List<Item> items;
  final Future<void> Function() persist;
  const ImportPage({super.key, required this.items, required this.persist});
  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  List<dc.Calendar> cals = [];
  String? calSel;
  int pre = 15;
  bool auto = false;
  String msg = '';
  final tc = TextEditingController();

  @override
  void initState() {
    super.initState();
    init();
  }

  @override
  void dispose() {
    tc.dispose();
    super.dispose();
  }

  Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    pre = p.getInt('imp_pre') ?? 15;
    auto = p.getBool('auto_imp') ?? false;
    final saved = p.getString('imp_cal');
    if (android) {
      cals = await listCalendars();
      if (saved != null && cals.any((c) => c.id == saved)) calSel = saved;
    }
    if (mounted) setState(() {});
  }

  Future<void> savePrefs() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('imp_pre', pre);
    await p.setBool('auto_imp', auto);
    final c = calSel;
    if (c != null) await p.setString('imp_cal', c);
  }

  Future<void> importText() async {
    final lines = tc.text.split('\n');
    final errs = <String>[];
    var ok = 0, failed = 0;
    for (var i = 0; i < lines.length; i++) {
      final p = parseLine(lines[i].replaceAll('\r', ''), i + 1, pre, i);
      final e = p.err;
      if (e != null) errs.add(e);
      final it = p.item;
      if (it == null) continue;
      widget.items.add(it);
      final r = await schedule(it);
      if (!r.startsWith('✔')) failed++;
      await syncCalendar(it);
      ok++;
    }
    await widget.persist();
    final b = StringBuffer(ok == 0 ? 'ما اتضافش حاجة.' : '✔ اتضاف $ok');
    if (failed > 0) b.write('، و$failed منهم التنبيه ما اتجدولش');
    if (errs.isNotEmpty) b.write('\n${errs.join('\n')}');
    if (mounted) setState(() => msg = b.toString());
  }

  Widget preBox() => DropdownButton<int>(
        value: pre,
        isExpanded: true,
        items: const [
          DropdownMenuItem(value: 0, child: Text('نبّهني في الميعاد')),
          DropdownMenuItem(value: 5, child: Text('قبلها بـ 5 دقايق')),
          DropdownMenuItem(value: 15, child: Text('قبلها بـ 15 دقيقة')),
          DropdownMenuItem(value: 30, child: Text('قبلها بـ 30 دقيقة')),
          DropdownMenuItem(value: 60, child: Text('قبلها بساعة')),
          DropdownMenuItem(value: 1440, child: Text('قبلها بيوم')),
        ],
        onChanged: (v) {
          setState(() => pre = v!);
          savePrefs();
        },
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('استيراد')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        const Text('وقت التنبيه للحاجات المستوردة'),
        preBox(),
        const SizedBox(height: 10),
        if (android)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('من تقويم الموبايل', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                if (cals.isEmpty) const Text('مفيش تقويمات. فعّل إذن التقويم من الإعدادات.'),
                if (cals.isNotEmpty)
                  DropdownButton<String>(
                    value: calSel,
                    isExpanded: true,
                    hint: const Text('اختار التقويم'),
                    items: cals
                        .where((c) => c.id != null)
                        .map((c) => DropdownMenuItem<String>(
                              value: c.id!,
                              child: Text('${c.name ?? "تقويم"}${c.accountName == null ? "" : "  (${c.accountName})"}', overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (v) {
                      setState(() => calSel = v);
                      savePrefs();
                    },
                  ),
                const SizedBox(height: 6),
                FilledButton(
                  onPressed: () async {
                    final c = calSel;
                    if (c == null) {
                      setState(() => msg = 'اختار التقويم الأول');
                      return;
                    }
                    setState(() => msg = 'جاري القراءة...');
                    await savePrefs();
                    final r = await importFromCalendar(widget.items, c, pre);
                    await widget.persist();
                    if (mounted) setState(() => msg = r);
                  },
                  child: const Text('استيراد المواعيد الجاية (90 يوم)'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('استيراد تلقائي لما أفتح التطبيق'),
                  value: auto,
                  onChanged: (v) {
                    if (calSel == null) {
                      setState(() => msg = 'اختار التقويم الأول');
                      return;
                    }
                    setState(() => auto = v);
                    savePrefs();
                  },
                ),
              ]),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('من نص منسوخ (Excel أو CSV)', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              const Text('سطر لكل مهمة: العنوان، التاريخ، الوقت، وبعدها اختياري: موعد أو مهمة، وعاجلة أو عادية أو منخفضة. افصل بفاصلة أو Tab. من Excel انسخ الخلايا والصقها هنا.'),
              const SizedBox(height: 8),
              TextField(
                controller: tc,
                minLines: 4,
                maxLines: 10,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: 'اجتماع العميل, 2026-12-01, 15:00, موعد, عاجلة\nتسليم التقرير, 3/12/2026, 10:30',
                ),
              ),
              const SizedBox(height: 8),
              FilledButton(onPressed: importText, child: const Text('استيراد النص')),
            ]),
          ),
        ),
        if (msg.isNotEmpty)
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(msg)),
          ),
      ]),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  List<Item> items = [];
  Timer? timer;

  @override
  void initState() {
    super.initState();
    load();
    // على ويندوز التطبيق بيراقب المواعيد وهو شغال (ممكن يكون مصغّر)
    timer = Timer.periodic(const Duration(seconds: 10), (_) => tick());
  }

  @override
  void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('items');
    if (raw != null) items = (jsonDecode(raw) as List).map((e) => Item.fromJson(e)).toList();
    // المهام القديمة اللي لسه متحطتش في التقويم
    var changed = false;
    for (final i in items) {
      if (!i.done && i.ev == null && !i.imp) { await syncCalendar(i); changed = changed || i.ev != null; }
    }
    // استيراد تلقائي من التقويم المختار (لو مفعّل)
    if (android && (p.getBool('auto_imp') ?? false) && p.getString('imp_cal') != null) {
      await importFromCalendar(items, p.getString('imp_cal')!, p.getInt('imp_pre') ?? 15);
      changed = true;
    }
    if (changed) await persist();
    if (mounted) setState(() {});
  }

  Future<void> persist() async =>
      (await SharedPreferences.getInstance()).setString('items', jsonEncode(items.map((e) => e.toJson()).toList()));

  void tick() {
    if (windows) {
      for (final i in items) {
        if (!i.done && !i.fired && DateTime.now().isAfter(i.at)) {
          i.fired = true;
          LocalNotification(title: i.head, body: i.body).show();
          SystemSound.play(SystemSoundType.alert);
          persist();
        }
      }
    }
    if (mounted) setState(() {});
  }

  void say(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 8)));
  }

  Future<void> add() async {
    final tc = TextEditingController();
    var appt = false, pri = 2, pre = 0;
    var when = DateTime.now().add(const Duration(minutes: 5));
    await showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('إضافة'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: tc, decoration: const InputDecoration(labelText: 'العنوان')),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                segments: const [ButtonSegment(value: false, label: Text('مهمة')), ButtonSegment(value: true, label: Text('موعد'))],
                selected: {appt},
                onSelectionChanged: (s) => set(() => appt = s.first),
              ),
              DropdownButton<int>(
                value: pri, isExpanded: true,
                items: const [DropdownMenuItem(value: 3, child: Text('عاجلة')), DropdownMenuItem(value: 2, child: Text('عادية')), DropdownMenuItem(value: 1, child: Text('منخفضة'))],
                onChanged: (v) => set(() => pri = v!),
              ),
              DropdownButton<int>(
                value: pre, isExpanded: true,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('نبّهني في الميعاد')),
                  DropdownMenuItem(value: 5, child: Text('قبلها بـ 5 دقايق')),
                  DropdownMenuItem(value: 15, child: Text('قبلها بـ 15 دقيقة')),
                  DropdownMenuItem(value: 30, child: Text('قبلها بـ 30 دقيقة')),
                  DropdownMenuItem(value: 60, child: Text('قبلها بساعة')),
                  DropdownMenuItem(value: 1440, child: Text('قبلها بيوم')),
                ],
                onChanged: (v) => set(() => pre = v!),
              ),
              ListTile(
                title: Text(hm(when)), trailing: const Icon(Icons.event),
                onTap: () async {
                  final d = await showDatePicker(context: c, initialDate: when, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 3650)));
                  if (d == null) return;
                  final t = await showTimePicker(context: c, initialTime: TimeOfDay.fromDateTime(when));
                  if (t == null) return;
                  set(() => when = DateTime(d.year, d.month, d.day, t.hour, t.minute));
                },
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
            FilledButton(
              onPressed: () async {
                if (tc.text.trim().isEmpty) return;
                final it = Item(DateTime.now().millisecondsSinceEpoch % 2147483647, tc.text.trim(), when.millisecondsSinceEpoch, pre, pri, appt);
                items.add(it);
                await persist();
                final r = await schedule(it);
                await syncCalendar(it);
                await persist();
                if (c.mounted) Navigator.pop(c);
                if (mounted) setState(() {});
                say(r);
              },
              child: const Text('إضافة'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = [...items]..sort((a, b) => a.done == b.done ? a.ts.compareTo(b.ts) : (a.done ? 1 : -1));
    return Scaffold(
      appBar: AppBar(title: const Text('مهامي ومواعيدي'), actions: [
        IconButton(
          tooltip: 'استيراد',
          icon: const Icon(Icons.download),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ImportPage(items: items, persist: persist))).then((_) { if (mounted) setState(() {}); }),
        ),
        IconButton(
          tooltip: 'الإعدادات',
          icon: const Icon(Icons.settings),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage())),
        ),
      ]),
      floatingActionButton: FloatingActionButton.extended(onPressed: add, icon: const Icon(Icons.add), label: const Text('إضافة')),
      body: list.isEmpty
          ? const Center(child: Text('مفيش حاجة لسه. اضغط إضافة.'))
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: list.length,
              itemBuilder: (c, n) {
                final i = list[n];
                final late = !i.done && DateTime.fromMillisecondsSinceEpoch(i.ts).isBefore(DateTime.now());
                return Card(
                  child: ListTile(
                    leading: Checkbox(value: i.done, onChanged: (v) { i.done = v!; schedule(i); syncCalendar(i).then((_) => persist()); setState(() {}); }),
                    title: Text((i.appt ? '📅 ' : '') + i.title, style: TextStyle(decoration: i.done ? TextDecoration.lineThrough : null, fontWeight: i.pri == 3 ? FontWeight.bold : null)),
                    subtitle: Text(hm(DateTime.fromMillisecondsSinceEpoch(i.ts)) + (late ? '  ·  فاتت' : ''), style: TextStyle(color: late ? Colors.red : null)),
                    trailing: IconButton(icon: const Icon(Icons.close), onPressed: () { plugin.cancel(i.id); removeFromCalendar(i); items.remove(i); persist(); setState(() {}); }),
                  ),
                );
              },
            ),
    );
  }
}
