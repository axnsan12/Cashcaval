import 'package:budget/database/tables.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

late String clientID;
late FinanceDatabase database;
late SharedPreferences sharedPreferences;
// Set once closeAppData (appRestart.dart) has closed the database for a restart. Work that takes
// something out of a queue to store it checks this first.
bool appDataClosed = false;
final uuid = Uuid();
