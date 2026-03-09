import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart';
import 'package:intl/intl.dart' as intl;
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/foundation.dart'; // إضافة هذا السطر

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  dynamic database;
  
  if (!kIsWeb) {
    try {
      database = await openDatabase(
        join(await getDatabasesPath(), 'brace_database.db'),
        onCreate: (db, version) {
          return db.execute(
            'CREATE TABLE events(id INTEGER PRIMARY KEY AUTOINCREMENT, status INTEGER, timestamp TEXT)',
          );
        },
        version: 1,
      );
    } catch (e) {
      debugPrint("Database error: $e");
    }
  }

  runApp(
    ChangeNotifierProvider(
      create: (context) => BraceProvider(database),
      child: const MedicalBraceApp(),
    ),
  );
}

class MedicalBraceApp extends StatelessWidget {
  const MedicalBraceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<BraceProvider>(
      builder: (context, provider, child) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Brace Monitor Pro',
          theme: provider.isDarkMode 
              ? ThemeData.dark(useMaterial3: true).copyWith(
                  textTheme: GoogleFonts.almaraiTextTheme(ThemeData.dark().textTheme),
                )
              : ThemeData(
                  useMaterial3: true,
                  colorScheme: ColorScheme.fromSeed(
                    seedColor: const Color(0xFF1A5276),
                    brightness: Brightness.light,
                  ),
                  textTheme: GoogleFonts.almaraiTextTheme(),
                ),
          home: const MainNavigator(),
        );
      },
    );
  }
}

enum AppMode { child, doctor }

class BraceProvider with ChangeNotifier {
  final dynamic db; // تغيير النوع ليكون مرناً
  BluetoothConnection? connection;
  bool isConnected = false;
  bool isConnecting = false;
  int currentStatus = 1; // 1: Worn, 0: Removed
  List<Map<String, dynamic>> history = [];

  // Modes & Settings
  AppMode appMode = AppMode.child;
  bool isDarkMode = false;
  bool isDemoMode = kIsWeb; // تفعيل وضع المحاكاة تلقائياً إذا كان متصفحاً

  // Stats
  Timer? _removalTimer;
  Duration currentRemovalDuration = Duration.zero;
  DateTime? removalStartTime;
  bool showAlert = false;

  Duration totalWearingTimeToday = Duration.zero;
  int dailyRemovalCount = 0;
  Duration longestRemovalDurationToday = Duration.zero;
  Map<int, double> weeklyWearingHours = {}; 

  BraceProvider(this.db) {
    _loadSettings();
    _loadAllData();
    if (!kIsWeb) _checkPermissions();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    isDarkMode = prefs.getBool('isDarkMode') ?? false;
    String? mode = prefs.getString('appMode');
    appMode = mode == 'doctor' ? AppMode.doctor : AppMode.child;
    notifyListeners();
  }

  void toggleDarkMode() async {
    isDarkMode = !isDarkMode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isDarkMode', isDarkMode);
    notifyListeners();
  }

  void setAppMode(AppMode mode) async {
    appMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('appMode', mode == AppMode.doctor ? 'doctor' : 'child');
    notifyListeners();
  }

  void toggleDemoMode() {
    isDemoMode = !isDemoMode;
    if (isDemoMode) disconnect();
    notifyListeners();
  }

  void simulateSensor(int status) {
    if (isDemoMode) updateStatus(status);
  }

  Future<void> _checkPermissions() async {
    if (kIsWeb) return;
    await [
      Permission.bluetooth,
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
      Permission.location,
    ].request();
  }

  Future<void> _loadAllData() async {
    if (db != null) {
      await _loadHistory();
      await _calculateStats();
    }
    notifyListeners();
  }

  Future<void> _loadHistory() async {
    if (db == null) return;
    history = await db.query('events', orderBy: 'timestamp DESC', limit: 100);
  }

  Future<void> _calculateStats() async {
    if (db == null) return;
    final now = DateTime.now();
    final todayStr = intl.DateFormat('yyyy-MM-dd').format(now);
    
    final todayEvents = await db.query(
      'events',
      where: 'timestamp LIKE ?',
      whereArgs: ['$todayStr%'],
      orderBy: 'timestamp ASC',
    );

    dailyRemovalCount = todayEvents.where((e) => e['status'] == 0).length;
    
    Duration totalWorn = Duration.zero;
    Duration maxRemoval = Duration.zero;
    
    for (int i = 0; i < todayEvents.length; i++) {
      final current = todayEvents[i];
      final currentStatus = current['status'] as int;
      final currentTs = DateTime.parse(current['timestamp'] as String);
      
      DateTime next = (i + 1 < todayEvents.length) 
          ? DateTime.parse(todayEvents[i+1]['timestamp'] as String)
          : now;
      
      final diff = next.difference(currentTs);
      if (currentStatus == 1) totalWorn += diff;
      else if (diff > maxRemoval) maxRemoval = diff;
    }
    
    totalWearingTimeToday = totalWorn;
    longestRemovalDurationToday = maxRemoval;

    // Weekly
    weeklyWearingHours.clear();
    for (int i = 0; i < 7; i++) {
      final day = now.subtract(Duration(days: i));
      final dayStr = intl.DateFormat('yyyy-MM-dd').format(day);
      final dayEvents = await db.query('events', where: 'timestamp LIKE ?', whereArgs: ['$dayStr%'], orderBy: 'timestamp ASC');
      
      Duration dayWorn = Duration.zero;
      for (int j = 0; j < dayEvents.length; j++) {
        final ts = DateTime.parse(dayEvents[j]['timestamp'] as String);
        final status = dayEvents[j]['status'] as int;
        DateTime next = (j + 1 < dayEvents.length) 
            ? DateTime.parse(dayEvents[j+1]['timestamp'] as String)
            : (i == 0 ? now : DateTime(day.year, day.month, day.day, 23, 59, 59));
        if (status == 1) dayWorn += next.difference(ts);
      }
      weeklyWearingHours[day.weekday] = dayWorn.inMinutes / 60.0;
    }
  }

  void updateStatus(int status) async {
    if (currentStatus == status) return;
    currentStatus = status;
    
    final timestamp = intl.DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now());
    if (db != null) {
      await db.insert('events', {'status': status, 'timestamp': timestamp});
      await _loadAllData();
    } else {
      // وضع المحاكاة بدون قاعدة بيانات
      history.insert(0, {'status': status, 'timestamp': timestamp});
      notifyListeners();
    }
    
    if (status == 0) _startRemovalTimer();
    else _stopRemovalTimer();
  }

  void _startRemovalTimer() {
    removalStartTime = DateTime.now();
    currentRemovalDuration = Duration.zero;
    showAlert = false;
    _removalTimer?.cancel();
    _removalTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      currentRemovalDuration = DateTime.now().difference(removalStartTime!);
      if (currentRemovalDuration.inMinutes >= 10 && !showAlert) {
        showAlert = true;
      }
      notifyListeners();
    });
  }

  void _stopRemovalTimer() {
    _removalTimer?.cancel();
    currentRemovalDuration = Duration.zero;
    removalStartTime = null;
    showAlert = false;
    notifyListeners();
  }

  String get smartSuggestion {
    if (dailyRemovalCount > 5) return "Brace was removed too frequently today. Try to keep it on longer.";
    if (totalWearingTimeToday.inHours < 8) return "Wearing time is low today. Consistency is key for recovery!";
    if (totalWearingTimeToday.inHours >= 10) return "Excellent work! You are following the treatment plan perfectly.";
    return "Keep up the good work! Your progress is steady.";
  }

  String get complianceScore {
    double hours = totalWearingTimeToday.inMinutes / 60.0;
    if (hours >= 10) return "Excellent";
    if (hours >= 8) return "Good";
    return "Needs improvement";
  }

  Future<void> connectToDevice(BluetoothDevice device) async {
    isConnecting = true;
    notifyListeners();
    try {
      connection = await BluetoothConnection.toAddress(device.address);
      isConnected = true;
      isConnecting = false;
      notifyListeners();

      connection!.input!.listen((data) {
        String message = utf8.decode(data).trim();
        if (message.contains("1")) updateStatus(1);
        else if (message.contains("0")) updateStatus(0);
      }).onDone(() {
        isConnected = false;
        notifyListeners();
      });
    } catch (e) {
      isConnected = false;
      isConnecting = false;
      notifyListeners();
    }
  }

  void disconnect() {
    connection?.dispose();
    isConnected = false;
    notifyListeners();
  }
}

class MainNavigator extends StatefulWidget {
  const MainNavigator({super.key});

  @override
  State<MainNavigator> createState() => _MainNavigatorState();
}

class _MainNavigatorState extends State<MainNavigator> {
  int _selectedIndex = 0;
  static const List<Widget> _pages = [
    BraceDashboard(),
    HistoryPage(),
    DoctorModePage(),
    SettingsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _pages[_selectedIndex],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) => setState(() => _selectedIndex = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Status'),
          NavigationDestination(icon: Icon(Icons.history_outlined), selectedIcon: Icon(Icons.history), label: 'History'),
          NavigationDestination(icon: Icon(Icons.medical_services_outlined), selectedIcon: Icon(Icons.medical_services), label: 'Doctor'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}

class BraceDashboard extends StatelessWidget {
  const BraceDashboard({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<BraceProvider>(context);
    bool isChild = provider.appMode == AppMode.child;

    return Scaffold(
      appBar: AppBar(
        title: Text(isChild ? 'My Magic Brace ✨' : 'Patient Dashboard'),
        actions: [
          if (provider.isDemoMode)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: Chip(label: Text('DEMO'), backgroundColor: Colors.amber),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            if (provider.showAlert) _buildAlert(),
            _buildStatusHero(provider),
            const SizedBox(height: 16),
            if (isChild) _buildChildView(provider) else _buildDoctorSummary(provider),
            const SizedBox(height: 16),
            _buildSmartSuggestion(provider),
          ],
        ),
      ),
    );
  }

  Widget _buildAlert() => Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(12)),
    child: const Row(
      children: [
        Icon(Icons.warning, color: Colors.white),
        SizedBox(width: 12),
        Expanded(child: Text('Alert: Brace removed for too long!', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
      ],
    ),
  );

  Widget _buildStatusHero(BraceProvider provider) {
    bool isWorn = provider.currentStatus == 1;
    bool isChild = provider.appMode == AppMode.child;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: isWorn ? Colors.green.withOpacity(0.1) : Colors.red.withOpacity(0.1),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: isWorn ? Colors.green : Colors.red, width: 2),
      ),
      child: Column(
        children: [
          isChild 
            ? Text(isWorn ? '🦖 Super Hero Mode!' : '☁️ Resting Time', style: const TextStyle(fontSize: 32))
            : Icon(isWorn ? Icons.verified : Icons.error, size: 64, color: isWorn ? Colors.green : Colors.red),
          const SizedBox(height: 16),
          Text(
            isWorn ? 'The brace is ON' : 'The brace is OFF',
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          if (provider.currentStatus == 0) ...[
            const SizedBox(height: 8),
            Text('Off for: ${_formatDuration(provider.currentRemovalDuration)}', style: const TextStyle(fontSize: 18, color: Colors.red)),
          ],
        ],
      ),
    );
  }

  Widget _buildChildView(BraceProvider provider) => Column(
    children: [
      Row(
        children: [
          Expanded(child: _buildInfoTile('Daily Score', '⭐ 95%', Colors.amber)),
          const SizedBox(width: 12),
          Expanded(child: _buildInfoTile('Worn Today', '${provider.totalWearingTimeToday.inHours}h', Colors.blue)),
        ],
      ),
    ],
  );

  Widget _buildDoctorSummary(BraceProvider provider) => Column(
    children: [
      _buildStatRow('Removals Today', '${provider.dailyRemovalCount}', Icons.remove_circle),
      _buildStatRow('Max Removal Time', _formatDuration(provider.longestRemovalDurationToday), Icons.timer),
      _buildStatRow('Compliance', provider.complianceScore, Icons.check_circle),
    ],
  );

  Widget _buildSmartSuggestion(BraceProvider provider) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), borderRadius: BorderRadius.circular(16)),
    child: Row(
      children: [
        const Icon(Icons.lightbulb, color: Colors.blue),
        const SizedBox(width: 12),
        Expanded(child: Text(provider.smartSuggestion, style: const TextStyle(fontStyle: FontStyle.italic))),
      ],
    ),
  );

  Widget _buildInfoTile(String title, String val, Color color) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(color: color.withOpacity(0.1), borderRadius: BorderRadius.circular(16)),
    child: Column(
      children: [
        Text(title, style: TextStyle(color: color, fontWeight: FontWeight.bold)),
        Text(val, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)),
      ],
    ),
  );

  Widget _buildStatRow(String l, String v, IconData i) => ListTile(
    leading: Icon(i, color: const Color(0xFF1A5276)),
    title: Text(l),
    trailing: Text(v, style: const TextStyle(fontWeight: FontWeight.bold)),
  );
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<BraceProvider>(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Brace History')),
      body: provider.history.isEmpty
          ? const Center(child: Text('No history found.'))
          : ListView.builder(
              itemCount: provider.history.length,
              itemBuilder: (context, index) {
                final e = provider.history[index];
                bool isWorn = e['status'] == 1;
                return ListTile(
                  leading: Icon(isWorn ? Icons.lock : Icons.lock_open, color: isWorn ? Colors.green : Colors.red),
                  title: Text(isWorn ? 'Worn' : 'Removed'),
                  subtitle: Text(e['timestamp']),
                );
              },
            ),
    );
  }
}

class DoctorModePage extends StatelessWidget {
  const DoctorModePage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<BraceProvider>(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Detailed Analytics')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Weekly Usage (Hours)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 24),
            SizedBox(
              height: 200,
              child: BarChart(BarChartData(
                barGroups: List.generate(7, (index) {
                  final day = DateTime.now().subtract(Duration(days: 6 - index)).weekday;
                  return BarChartGroupData(x: index, barRods: [BarChartRodData(toY: provider.weeklyWearingHours[day] ?? 0, color: const Color(0xFF1A5276), width: 16)]);
                }),
                titlesData: FlTitlesData(
                  bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, getTitlesWidget: (v, m) => Text(['M','T','W','T','F','S','S'][v.toInt() % 7], style: const TextStyle(fontSize: 10)))),
                  leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 30)),
                  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                ),
                gridData: const FlGridData(show: false),
                borderData: FlBorderData(show: false),
              )),
            ),
            const SizedBox(height: 32),
            _buildStatCard('Weekly Compliance', '88%', Colors.green),
            _buildStatCard('Total Active Days', '14 Days', Colors.blue),
            _buildStatCard('Alert Frequency', 'Low', Colors.orange),
          ],
        ),
      ),
    );
  }

  Widget _buildStatCard(String t, String v, Color c) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: ListTile(
      title: Text(t),
      trailing: Text(v, style: TextStyle(color: c, fontWeight: FontWeight.bold, fontSize: 18)),
    ),
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<BraceProvider>(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          SwitchListTile(
            title: const Text('Dark Mode'),
            secondary: const Icon(Icons.dark_mode),
            value: provider.isDarkMode,
            onChanged: (_) => provider.toggleDarkMode(),
          ),
          ListTile(
            title: const Text('App Mode'),
            subtitle: Text(provider.appMode == AppMode.child ? 'Child Friendly' : 'Doctor Mode'),
            leading: const Icon(Icons.style),
            onTap: () => provider.setAppMode(provider.appMode == AppMode.child ? AppMode.doctor : AppMode.child),
          ),
          SwitchListTile(
            title: const Text('Demo / Simulation Mode'),
            subtitle: const Text('Test app without Arduino'),
            secondary: const Icon(Icons.bug_report),
            value: provider.isDemoMode,
            onChanged: (_) => provider.toggleDemoMode(),
          ),
          if (provider.isDemoMode) ...[
            const Divider(),
            const Padding(padding: EdgeInsets.all(16), child: Text('SIMULATION TOOLS')),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ElevatedButton(onPressed: () => provider.simulateSensor(1), style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white), child: const Text('Simulate WEAR (1)')),
                ElevatedButton(onPressed: () => provider.simulateSensor(0), style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white), child: const Text('Simulate REMOVE (0)')),
              ],
            ),
          ],
          const Divider(),
          ListTile(
            title: const Text('Bluetooth Setup'),
            leading: const Icon(Icons.bluetooth),
            onTap: () => _showDevicePicker(context, provider),
          ),
        ],
      ),
    );
  }

  void _showDevicePicker(BuildContext context, BraceProvider provider) async {
    List<BluetoothDevice> devices = await FlutterBluetoothSerial.instance.getBondedDevices();
    if (!context.mounted) return;
    showModalBottomSheet(
      context: context,
      builder: (context) => ListView.builder(
        itemCount: devices.length,
        itemBuilder: (context, i) => ListTile(
          title: Text(devices[i].name ?? 'Unknown'),
          onTap: () { provider.connectToDevice(devices[i]); Navigator.pop(context); },
        ),
      ),
    );
  }
}

String _formatDuration(Duration d) {
  String twoDigits(int n) => n.toString().padLeft(2, "0");
  return "${twoDigits(d.inHours)}:${twoDigits(d.inMinutes.remainder(60))}:${twoDigits(d.inSeconds.remainder(60))}";
}
