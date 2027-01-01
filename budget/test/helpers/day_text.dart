import 'package:intl/intl.dart';

// "Mar 28", and "Mar 28, 2026" once that year is over: a day as the lists and chips of the app show it.
String dayText(DateTime day) =>
    (day.year == DateTime.now().year ? DateFormat.MMMd("en") : DateFormat.yMMMd("en")).format(day);
