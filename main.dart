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
  Item(this.id, this.title, this.ts, this.pre, this.pri, this.appt,
      {this.done = false, this.fired = false, this.ev});
  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'ts': ts, 'pre': pre, 'pri': pri, 'appt': appt, 'done': done, 'fired': fired, 'ev': ev};
  factory Item.fromJson(Map<String, dynamic> j) => Item(j['id'], j['title'], j['ts'], j['pre'], j['pri'], j['appt'], done: j['done'], fired: j['fired'], ev: j['ev']);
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
  if (!android || calId == null) return;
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
      if (!i.done && i.ev == null) { await syncCalendar(i); changed = changed || i.ev != null; }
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
