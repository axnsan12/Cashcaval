import 'package:budget/struct/merchantNames.dart' show foldDiacritics;

// The words that dates are printed with, in every language of the app (docs/features/external-accounts.md
// §5.4): months, weekdays, today and yesterday. The names come from the locale data of the intl package, with
// other spellings that apps print, and Serbian in both scripts. A scan and a statement read them only in the
// recognized languages (recognizedLanguages.dart), because an ordinary word of one language can be a month in
// another.

// The words of one language, for months from January and for weekdays from Monday. `|` separates the forms of
// one word, the full name first.
class DateWordList {
  const DateWordList({required this.months, required this.weekdays, required this.today, required this.yesterday, this.dayBefore});

  final List<String> months;
  final List<String> weekdays;
  final String today;
  final String yesterday;
  // The word for two days ago, where a language has a common one.
  final String? dayBefore;
}

// By the language keys of the app's settings (`supportedLocales`).
const Map<String, DateWordList> dateWordLists = {
  "en": DateWordList(
    months: ["January|Jan", "February|Feb", "March|Mar", "April|Apr", "May", "June|Jun", "July|Jul", "August|Aug", "September|Sep|Sept", "October|Oct", "November|Nov", "December|Dec"],
    weekdays: ["Monday|Mon", "Tuesday|Tue|tues", "Wednesday|Wed", "Thursday|Thu|thur|thurs", "Friday|Fri", "Saturday|Sat", "Sunday|Sun"],
    today: "Today",
    yesterday: "Yesterday",
    dayBefore: "day before yesterday",
  ),
  "fr": DateWordList(
    months: ["janvier|janv|jan", "février|févr|fév", "mars", "avril|avr", "mai", "juin", "juillet|juil|juill", "août", "septembre|sept", "octobre|oct", "novembre|nov", "décembre|déc"],
    weekdays: ["lundi|lun", "mardi|mar", "mercredi|mer", "jeudi|jeu", "vendredi|ven", "samedi|sam", "dimanche|dim"],
    today: "Aujourd'hui",
    yesterday: "Hier",
    dayBefore: "Avant-hier",
  ),
  "es": DateWordList(
    months: ["enero|ene", "febrero|feb", "marzo|mar", "abril|abr", "mayo|may", "junio|jun", "julio|jul", "agosto|ago", "septiembre|sept|sep|setiembre|set", "octubre|oct", "noviembre|nov", "diciembre|dic"],
    weekdays: ["lunes|lun", "martes|mar", "miércoles|mié", "jueves|jue", "viernes|vie", "sábado|sáb", "domingo|dom"],
    today: "Hoy",
    yesterday: "Ayer",
    dayBefore: "Anteayer",
  ),
  "zh": DateWordList(
    months: ["1月|01月|一月", "2月|02月|二月", "3月|03月|三月", "4月|04月|四月", "5月|05月|五月", "6月|06月|六月", "7月|07月|七月", "8月|08月|八月", "9月|09月|九月", "10月|十月", "11月|十一月", "12月|十二月"],
    weekdays: ["星期一|周一", "星期二|周二", "星期三|周三", "星期四|周四", "星期五|周五", "星期六|周六", "星期日|周日"],
    today: "今天",
    yesterday: "昨天",
  ),
  "zh_Hant": DateWordList(
    months: ["1月|01月", "2月|02月", "3月|03月", "4月|04月", "5月|05月", "6月|06月", "7月|07月", "8月|08月", "9月|09月", "10月", "11月", "12月"],
    weekdays: ["星期一|週一", "星期二|週二", "星期三|週三", "星期四|週四", "星期五|週五", "星期六|週六", "星期日|週日"],
    today: "今天",
    yesterday: "昨天",
  ),
  "hi": DateWordList(
    months: ["जनवरी|जन", "फ़रवरी|फ़र", "मार्च", "अप्रैल", "मई", "जून", "जुलाई|जुल", "अगस्त|अग", "सितंबर|सित", "अक्टूबर|अक्टू", "नवंबर|नव", "दिसंबर|दिस"],
    weekdays: ["सोमवार|सोम", "मंगलवार|मंगल", "बुधवार|बुध", "गुरुवार|गुरु", "शुक्रवार|शुक्र", "शनिवार|शनि", "रविवार|रवि"],
    today: "आज",
    yesterday: "कल",
  ),
  "ar": DateWordList(
    months: ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"],
    weekdays: ["الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"],
    today: "اليوم",
    yesterday: "أمس",
  ),
  "pt": DateWordList(
    months: ["janeiro|jan", "fevereiro|fev", "março|mar", "abril|abr", "maio|mai", "junho|jun", "julho|jul", "agosto|ago", "setembro|set", "outubro|out", "novembro|nov", "dezembro|dez"],
    weekdays: ["segunda-feira|seg", "terça-feira|ter", "quarta-feira|qua", "quinta-feira|qui", "sexta-feira|sex", "sábado|sáb", "domingo|dom"],
    today: "Hoje",
    yesterday: "Ontem",
    dayBefore: "Anteontem",
  ),
  "pt_PT": DateWordList(
    months: ["janeiro|jan", "fevereiro|fev", "março|mar", "abril|abr", "maio|mai", "junho|jun", "julho|jul", "agosto|ago", "setembro|set", "outubro|out", "novembro|nov", "dezembro|dez"],
    weekdays: ["segunda-feira|segunda", "terça-feira|terça", "quarta-feira|quarta", "quinta-feira|quinta", "sexta-feira|sexta", "sábado", "domingo"],
    today: "Hoje",
    yesterday: "Ontem",
    dayBefore: "Anteontem",
  ),
  "ru": DateWordList(
    months: ["января|январь|янв", "февраля|февраль|февр", "марта|март|мар", "апреля|апрель|апр", "мая|май", "июня|июнь|июн", "июля|июль|июл", "августа|август|авг", "сентября|сентябрь|сент", "октября|октябрь|окт", "ноября|ноябрь|нояб", "декабря|декабрь|дек"],
    weekdays: ["понедельник|пн", "вторник|вт", "среда|ср", "четверг|чт", "пятница|пт", "суббота|сб", "воскресенье|вс"],
    today: "Сегодня",
    yesterday: "Вчера",
  ),
  "ja": DateWordList(
    months: ["1月|01月", "2月|02月", "3月|03月", "4月|04月", "5月|05月", "6月|06月", "7月|07月", "8月|08月", "9月|09月", "10月", "11月", "12月"],
    weekdays: ["月曜日|月", "火曜日|火", "水曜日|水", "木曜日|木", "金曜日|金", "土曜日|土", "日曜日|日"],
    today: "今日",
    yesterday: "昨日",
  ),
  "de": DateWordList(
    months: ["Januar|Jan|Jänner", "Februar|Feb", "März|Mär|Mrz", "April|Apr", "Mai", "Juni|Jun", "Juli|Jul", "August|Aug", "September|Sept|Sep", "Oktober|Okt", "November|Nov", "Dezember|Dez"],
    weekdays: ["Montag|Mo", "Dienstag|Di", "Mittwoch|Mi", "Donnerstag|Do", "Freitag|Fr", "Samstag|Sa", "Sonntag|So"],
    today: "Heute",
    yesterday: "Gestern",
    dayBefore: "Vorgestern",
  ),
  "ko": DateWordList(
    months: ["1월|01월", "2월|02월", "3월|03월", "4월|04월", "5월|05월", "6월|06월", "7월|07월", "8월|08월", "9월|09월", "10월", "11월", "12월"],
    weekdays: ["월요일|월", "화요일|화", "수요일|수", "목요일|목", "금요일|금", "토요일|토", "일요일|일"],
    today: "오늘",
    yesterday: "어제",
  ),
  "tr": DateWordList(
    months: ["Ocak|Oca", "Şubat|Şub", "Mart|Mar", "Nisan|Nis", "Mayıs|May", "Haziran|Haz", "Temmuz|Tem", "Ağustos|Ağu", "Eylül|Eyl", "Ekim|Eki", "Kasım|Kas", "Aralık|Ara"],
    weekdays: ["Pazartesi|Pzt", "Salı|Sal", "Çarşamba|Çar", "Perşembe|Per", "Cuma|Cum", "Cumartesi|Cmt", "Pazar|Paz"],
    today: "Bugün",
    yesterday: "Dün",
  ),
  "it": DateWordList(
    months: ["gennaio|gen", "febbraio|feb", "marzo|mar", "aprile|apr", "maggio|mag", "giugno|giu", "luglio|lug", "agosto|ago", "settembre|set|sett", "ottobre|ott", "novembre|nov", "dicembre|dic"],
    weekdays: ["lunedì|lun", "martedì|mar", "mercoledì|mer", "giovedì|gio", "venerdì|ven", "sabato|sab", "domenica|dom"],
    today: "Oggi",
    yesterday: "Ieri",
  ),
  "vi": DateWordList(
    months: ["tháng 1|thg 1|tháng 01|thg 01", "tháng 2|thg 2|tháng 02|thg 02", "tháng 3|thg 3|tháng 03|thg 03", "tháng 4|thg 4|tháng 04|thg 04", "tháng 5|thg 5|tháng 05|thg 05", "tháng 6|thg 6|tháng 06|thg 06", "tháng 7|thg 7|tháng 07|thg 07", "tháng 8|thg 8|tháng 08|thg 08", "tháng 9|thg 9|tháng 09|thg 09", "tháng 10|thg 10", "tháng 11|thg 11", "tháng 12|thg 12"],
    weekdays: ["Thứ Hai|Thứ 2", "Thứ Ba|Thứ 3", "Thứ Tư|Thứ 4", "Thứ Năm|Thứ 5", "Thứ Sáu|Thứ 6", "Thứ Bảy|Thứ 7", "Chủ Nhật|CN"],
    today: "Hôm nay",
    yesterday: "Hôm qua",
  ),
  "pl": DateWordList(
    months: ["stycznia|styczeń|sty", "lutego|luty|lut", "marca|marzec|mar", "kwietnia|kwiecień|kwi", "maja|maj", "czerwca|czerwiec|cze", "lipca|lipiec|lip", "sierpnia|sierpień|sie", "września|wrzesień|wrz", "października|październik|paź", "listopada|listopad|lis", "grudnia|grudzień|gru"],
    weekdays: ["poniedziałek|pon", "wtorek|wt", "środa|śr", "czwartek|czw", "piątek|pt", "sobota|sob", "niedziela|niedz"],
    today: "Dzisiaj|Dziś",
    yesterday: "Wczoraj",
    dayBefore: "Przedwczoraj",
  ),
  "nl": DateWordList(
    months: ["januari|jan", "februari|feb", "maart|mrt|maa", "april|apr", "mei", "juni|jun", "juli|jul", "augustus|aug", "september|sep", "oktober|okt", "november|nov", "december|dec"],
    weekdays: ["maandag|ma", "dinsdag|di", "woensdag|wo", "donderdag|do", "vrijdag|vr", "zaterdag|za", "zondag|zo"],
    today: "Vandaag",
    yesterday: "Gisteren",
    dayBefore: "Eergisteren",
  ),
  "th": DateWordList(
    months: ["มกราคม|ม.ค", "กุมภาพันธ์|ก.พ", "มีนาคม|มี.ค", "เมษายน|เม.ย", "พฤษภาคม|พ.ค", "มิถุนายน|มิ.ย", "กรกฎาคม|ก.ค", "สิงหาคม|ส.ค", "กันยายน|ก.ย", "ตุลาคม|ต.ค", "พฤศจิกายน|พ.ย", "ธันวาคม|ธ.ค"],
    weekdays: ["วันจันทร์|จันทร์", "วันอังคาร|อังคาร", "วันพุธ|พุธ", "วันพฤหัสบดี|พฤหัส", "วันศุกร์|ศุกร์", "วันเสาร์|เสาร์", "วันอาทิตย์|อาทิตย์"],
    today: "วันนี้",
    yesterday: "เมื่อวาน",
  ),
  "cs": DateWordList(
    months: ["ledna|leden|led", "února|únor|úno", "března|březen|bře", "dubna|duben|dub", "května|květen|kvě", "června|červen|čvn", "července|červenec|čvc", "srpna|srpen|srp", "září|zář", "října|říjen|říj", "listopadu|listopad|lis", "prosince|prosinec|pro"],
    weekdays: ["pondělí|po", "úterý|út", "středa|st", "čtvrtek|čt", "pátek|pá", "sobota|so", "neděle|ne"],
    today: "Dnes",
    yesterday: "Včera",
  ),
  "bn": DateWordList(
    months: ["জানুয়ারি|জানু", "ফেব্রুয়ারি|ফেব", "মার্চ", "এপ্রিল|এপ্রি", "মে", "জুন", "জুলাই|জুল", "আগস্ট|আগ", "সেপ্টেম্বর|সেপ|সেপ্ট", "অক্টোবর|অক্টো", "নভেম্বর|নভে", "ডিসেম্বর|ডিসে"],
    weekdays: ["সোমবার|সোম", "মঙ্গলবার|মঙ্গল", "বুধবার|বুধ", "বৃহস্পতিবার|বৃহস্পতি", "শুক্রবার|শুক্র", "শনিবার|শনি", "রবিবার|রবি"],
    today: "আজ",
    yesterday: "গতকাল",
  ),
  "da": DateWordList(
    months: ["januar|jan", "februar|feb", "marts|mar", "april|apr", "maj", "juni|jun", "juli|jul", "august|aug", "september|sep", "oktober|okt", "november|nov", "december|dec"],
    weekdays: ["mandag|man", "tirsdag|tirs", "onsdag|ons", "torsdag|tors", "fredag|fre", "lørdag|lør", "søndag|søn"],
    today: "I dag",
    yesterday: "I går",
  ),
  "fil": DateWordList(
    months: ["Enero|Ene", "Pebrero|Peb", "Marso|Mar", "Abril|Abr", "Mayo|May", "Hunyo|Hun", "Hulyo|Hul", "Agosto|Ago", "Setyembre|Set", "Oktubre|Okt", "Nobyembre|Nob", "Disyembre|Dis"],
    weekdays: ["Lunes|Lun", "Martes|Mar", "Miyerkules|Miy", "Huwebes|Huw", "Biyernes|Biy", "Sabado|Sab", "Linggo|Lin"],
    today: "Ngayon|Ngayong araw",
    yesterday: "Kahapon",
  ),
  "fi": DateWordList(
    months: ["tammikuuta|tammikuu|tammi", "helmikuuta|helmikuu|helmi", "maaliskuuta|maaliskuu|maalis", "huhtikuuta|huhtikuu|huhti", "toukokuuta|toukokuu|touko", "kesäkuuta|kesäkuu|kesä", "heinäkuuta|heinäkuu|heinä", "elokuuta|elokuu|elo", "syyskuuta|syyskuu|syys", "lokakuuta|lokakuu|loka", "marraskuuta|marraskuu|marras", "joulukuuta|joulukuu|joulu"],
    weekdays: ["maanantaina|maanantai|ma", "tiistaina|tiistai|ti", "keskiviikkona|keskiviikko|ke", "torstaina|torstai|to", "perjantaina|perjantai|pe", "lauantaina|lauantai|la", "sunnuntaina|sunnuntai|su"],
    today: "Tänään",
    yesterday: "Eilen",
  ),
  "el": DateWordList(
    months: ["Ιανουαρίου|Ιανουάριος|Ιαν", "Φεβρουαρίου|Φεβρουάριος|Φεβ", "Μαρτίου|Μάρτιος|Μαρ", "Απριλίου|Απρίλιος|Απρ", "Μαΐου|Μάιος|Μαΐ", "Ιουνίου|Ιούνιος|Ιουν", "Ιουλίου|Ιούλιος|Ιουλ", "Αυγούστου|Αύγουστος|Αυγ", "Σεπτεμβρίου|Σεπτέμβριος|Σεπ", "Οκτωβρίου|Οκτώβριος|Οκτ", "Νοεμβρίου|Νοέμβριος|Νοε", "Δεκεμβρίου|Δεκέμβριος|Δεκ"],
    weekdays: ["Δευτέρα|Δευ", "Τρίτη|Τρί", "Τετάρτη|Τετ", "Πέμπτη|Πέμ", "Παρασκευή|Παρ", "Σάββατο|Σάβ", "Κυριακή|Κυρ"],
    today: "Σήμερα",
    yesterday: "Εχθές|Χθες|Χτες",
  ),
  "gu": DateWordList(
    months: ["જાન્યુઆરી|જાન્યુ", "ફેબ્રુઆરી|ફેબ્રુ", "માર્ચ", "એપ્રિલ", "મે", "જૂન", "જુલાઈ", "ઑગસ્ટ", "સપ્ટેમ્બર|સપ્ટે", "ઑક્ટોબર|ઑક્ટો", "નવેમ્બર|નવે", "ડિસેમ્બર|ડિસે"],
    weekdays: ["સોમવાર|સોમ", "મંગળવાર|મંગળ", "બુધવાર|બુધ", "ગુરુવાર|ગુરુ", "શુક્રવાર|શુક્ર", "શનિવાર|શનિ", "રવિવાર|રવિ"],
    today: "આજે",
    yesterday: "ગઇકાલે",
  ),
  "he": DateWordList(
    months: ["ינואר|ינו|בינואר|בינו", "פברואר|פבר|בפברואר|בפבר", "מרץ|במרץ", "אפריל|אפר|באפריל|באפר", "מאי|במאי", "יוני|ביוני", "יולי|ביולי", "אוגוסט|אוג|באוגוסט|באוג", "ספטמבר|ספט|בספטמבר|בספט", "אוקטובר|אוק|באוקטובר|באוק", "נובמבר|נוב|בנובמבר|בנוב", "דצמבר|דצמ|בדצמבר|בדצמ"],
    weekdays: ["יום שני|יום ב", "יום שלישי|יום ג", "יום רביעי|יום ד", "יום חמישי|יום ה", "יום שישי|יום ו", "יום שבת|שבת", "יום ראשון|יום א"],
    today: "היום",
    yesterday: "אתמול",
  ),
  "hu": DateWordList(
    months: ["január|jan", "február|febr", "március|márc", "április|ápr", "május|máj", "június|jún", "július|júl", "augusztus|aug", "szeptember|szept", "október|okt", "november|nov", "december|dec"],
    weekdays: ["hétfő|H", "kedd|K", "szerda|Sze", "csütörtök|Cs", "péntek|P", "szombat|Szo", "vasárnap|V"],
    today: "Ma",
    yesterday: "Tegnap",
  ),
  "id": DateWordList(
    months: ["Januari|Jan", "Februari|Feb", "Maret|Mar", "April|Apr", "Mei", "Juni|Jun", "Juli|Jul", "Agustus|Agu|Ags|Agt", "September|Sep", "Oktober|Okt", "November|Nov|Nop", "Desember|Des"],
    weekdays: ["Senin|Sen", "Selasa|Sel", "Rabu|Rab", "Kamis|Kam", "Jumat|Jum", "Sabtu|Sab", "Minggu|Min"],
    today: "Hari ini",
    yesterday: "Kemarin",
  ),
  "ms": DateWordList(
    months: ["Januari|Jan", "Februari|Feb", "Mac", "April|Apr", "Mei", "Jun", "Julai|Jul", "Ogos|Ogo", "September|Sep", "Oktober|Okt", "November|Nov", "Disember|Dis"],
    weekdays: ["Isnin|Isn", "Selasa|Sel", "Rabu|Rab", "Khamis|Kha", "Jumaat|Jum", "Sabtu|Sab", "Ahad|Ahd"],
    today: "Hari ini",
    yesterday: "Semalam",
  ),
  "ml": DateWordList(
    months: ["ജനുവരി|ജനു", "ഫെബ്രുവരി|ഫെബ്രു", "മാർച്ച്|മാർ", "ഏപ്രിൽ|ഏപ്രി", "മേയ്", "ജൂൺ", "ജൂലൈ", "ഓഗസ്റ്റ്|ഓഗ", "സെപ്റ്റംബർ|സെപ്റ്റം", "ഒക്‌ടോബർ|ഒക്ടോ", "നവംബർ|നവം", "ഡിസംബർ|ഡിസം"],
    weekdays: ["തിങ്കളാഴ്‌ച|തിങ്കൾ", "ചൊവ്വാഴ്ച|ചൊവ്വാഴ്‌ച|ചൊവ്വ", "ബുധനാഴ്‌ച|ബുധൻ", "വ്യാഴാഴ്‌ച|വ്യാഴം", "വെള്ളിയാഴ്‌ച|വെള്ളി", "ശനിയാഴ്‌ച|ശനി", "ഞായറാഴ്‌ച|ഞായർ"],
    today: "ഇന്നേദിവസം",
    yesterday: "തലേനാള്",
  ),
  "mr": DateWordList(
    months: ["जानेवारी|जाने", "फेब्रुवारी|फेब्रु", "मार्च", "एप्रिल|एप्रि", "मे", "जून", "जुलै", "ऑगस्ट|ऑग", "सप्टेंबर|सप्टें", "ऑक्टोबर|ऑक्टो", "नोव्हेंबर|नोव्हें", "डिसेंबर|डिसें"],
    weekdays: ["सोमवार|सोम", "मंगळवार|मंगळ", "बुधवार|बुध", "गुरुवार|गुरु", "शुक्रवार|शुक्र", "शनिवार|शनि", "रविवार|रवि"],
    today: "आज",
    yesterday: "काल",
  ),
  "no": DateWordList(
    months: ["januar|jan", "februar|feb", "mars|mar", "april|apr", "mai", "juni|jun", "juli|jul", "august|aug", "september|sep", "oktober|okt", "november|nov", "desember|des"],
    weekdays: ["mandag|man", "tirsdag|tir", "onsdag|ons", "torsdag|tor", "fredag|fre", "lørdag|lør", "søndag|søn"],
    today: "I dag",
    yesterday: "I går",
  ),
  "fa": DateWordList(
    months: ["ژانویهٔ|ژانویه", "فوریهٔ|فوریه", "مارس", "آوریل", "مهٔ|مه", "ژوئن", "ژوئیهٔ|ژوئیه", "اوت", "سپتامبر", "اکتبر", "نوامبر", "دسامبر"],
    weekdays: ["دوشنبه", "سه‌شنبه", "چهارشنبه", "پنجشنبه", "جمعه", "شنبه", "یکشنبه"],
    today: "امروز",
    yesterday: "دیروز",
  ),
  "ro": DateWordList(
    months: ["ianuarie|ian", "februarie|feb", "martie|mar", "aprilie|apr", "mai", "iunie|iun", "iulie|iul", "august|aug", "septembrie|sept|sep", "octombrie|oct", "noiembrie|nov|noi|noie", "decembrie|dec"],
    weekdays: ["luni|lun", "marți|mar", "miercuri|mie", "joi", "vineri|vin", "sâmbătă|sâm", "duminică|dum"],
    today: "Astăzi|azi",
    yesterday: "Ieri",
    dayBefore: "alaltăieri",
  ),
  "sv": DateWordList(
    months: ["januari|jan", "februari|feb", "mars|mar", "april|apr", "maj", "juni|jun", "juli|jul", "augusti|aug", "september|sep|sept", "oktober|okt", "november|nov", "december|dec"],
    weekdays: ["måndag|mån", "tisdag|tis", "onsdag|ons", "torsdag|tors", "fredag|fre", "lördag|lör", "söndag|sön"],
    today: "I dag",
    yesterday: "I går",
  ),
  "ta": DateWordList(
    months: ["ஜனவரி|ஜன", "பிப்ரவரி|பிப்", "மார்ச்|மார்", "ஏப்ரல்|ஏப்", "மே", "ஜூன்", "ஜூலை", "ஆகஸ்ட்|ஆக", "செப்டம்பர்|செப்", "அக்டோபர்|அக்", "நவம்பர்|நவ", "டிசம்பர்|டிச"],
    weekdays: ["திங்கள்|திங்", "செவ்வாய்|செவ்", "புதன்|புத", "வியாழன்|வியா", "வெள்ளி|வெள்", "சனி", "ஞாயிறு|ஞாயி"],
    today: "இன்று",
    yesterday: "நேற்று",
  ),
  "te": DateWordList(
    months: ["జనవరి|జన", "ఫిబ్రవరి|ఫిబ్ర", "మార్చి", "ఏప్రిల్|ఏప్రి", "మే", "జూన్", "జులై", "ఆగస్టు|ఆగ", "సెప్టెంబర్|సెప్టెం", "అక్టోబర్|అక్టో", "నవంబర్|నవం", "డిసెంబర్|డిసెం"],
    weekdays: ["సోమవారం|సోమ", "మంగళవారం|మంగళ", "బుధవారం|బుధ", "గురువారం|గురు", "శుక్రవారం|శుక్ర", "శనివారం|శని", "ఆదివారం|ఆది"],
    today: "ఈ రోజు",
    yesterday: "నిన్న",
  ),
  "uk": DateWordList(
    months: ["січня|січень|січ", "лютого|лютий|лют", "березня|березень|бер", "квітня|квітень|квіт", "травня|травень|трав", "червня|червень|черв", "липня|липень|лип", "серпня|серпень|серп", "вересня|вересень|вер", "жовтня|жовтень|жовт", "листопада|листопад|лист", "грудня|грудень|груд"],
    weekdays: ["понеділок|пн", "вівторок|вт", "середа|ср", "четвер|чт", "пʼятниця|пт", "субота|сб", "неділя|нд"],
    today: "Сьогодні",
    yesterday: "Вчора",
  ),
  "ur": DateWordList(
    months: ["جنوری", "فروری", "مارچ", "اپریل", "مئی", "جون", "جولائی", "اگست", "ستمبر", "اکتوبر", "نومبر", "دسمبر"],
    weekdays: ["پیر", "منگل", "بدھ", "جمعرات", "جمعہ", "ہفتہ", "اتوار"],
    today: "آج",
    yesterday: "کل",
  ),
  "sr": DateWordList(
    months: ["јануар|јан|januar|jan", "фебруар|феб|februar|feb", "март|мар|mart|mar", "април|апр|april|apr", "мај|maj", "јун|jun", "јул|jul", "август|авг|avgust|avg", "септембар|сеп|septembar|sep", "октобар|окт|oktobar|okt", "новембар|нов|novembar|nov", "децембар|дец|decembar|dec"],
    weekdays: ["понедељак|пон|ponedeljak", "уторак|уто|utorak", "среда|сре|sreda", "четвртак|чет|četvrtak", "петак|пет|petak", "субота|суб|subota", "недеља|нед|nedelja"],
    today: "Данас|Danas",
    yesterday: "Јучер|Jučer|Juče",
  ),
  "sw": DateWordList(
    months: ["Januari|Jan", "Februari|Feb", "Machi|Mac", "Aprili|Apr", "Mei", "Juni|Jun", "Julai|Jul", "Agosti|Ago", "Septemba|Sep", "Oktoba|Okt", "Novemba|Nov", "Desemba|Des"],
    weekdays: ["Jumatatu", "Jumanne", "Jumatano", "Alhamisi", "Ijumaa", "Jumamosi", "Jumapili"],
    today: "Leo",
    yesterday: "Jana",
  ),
  "bg": DateWordList(
    months: ["януари|яну", "февруари|фев", "март", "април|апр", "май", "юни", "юли", "август|авг", "септември|сеп", "октомври|окт", "ноември|ное", "декември|дек"],
    weekdays: ["понеделник|пн", "вторник|вт", "сряда|ср", "четвъртък|чт", "петък|пт", "събота|сб", "неделя|нд"],
    today: "Днес",
    yesterday: "Вчера",
  ),
  "sk": DateWordList(
    months: ["januára|január|jan", "februára|február|feb", "marca|marec|mar", "apríla|apríl|apr", "mája|máj", "júna|jún", "júla|júl", "augusta|august|aug", "septembra|september|sep", "októbra|október|okt", "novembra|november|nov", "decembra|december|dec"],
    weekdays: ["pondelok|po", "utorok|ut", "streda|st", "štvrtok|št", "piatok|pi", "sobota|so", "nedeľa|ne"],
    today: "Dnes",
    yesterday: "Včera",
  ),
  "mk": DateWordList(
    months: ["јануари|јан", "февруари|фев", "март|мар", "април|апр", "мај", "јуни|јун", "јули|јул", "август|авг", "септември|сеп", "октомври|окт", "ноември|ное", "декември|дек"],
    weekdays: ["понеделник|пон", "вторник|вто", "среда|сре", "четврток|чет", "петок|пет", "сабота|саб", "недела|нед"],
    today: "Денес",
    yesterday: "Вчера",
  ),
  "af": DateWordList(
    months: ["Januarie|Jan", "Februarie|Feb", "Maart|Mrt", "April|Apr", "Mei", "Junie|Jun", "Julie|Jul", "Augustus|Aug", "September|Sep", "Oktober|Okt", "November|Nov", "Desember|Des"],
    weekdays: ["Maandag|Ma", "Dinsdag|Di", "Woensdag|Wo", "Donderdag|Do", "Vrydag|Vr", "Saterdag|Sa", "Sondag|So"],
    today: "Vandag",
    yesterday: "Gister",
  ),
};

// Returns the language key of a locale name, such as "de" for "de_AT", or null when the app doesn't have the
// language.
String? dateLanguageOf(String? locale) {
  if (locale == null) return null;
  String name = locale.replaceAll("-", "_");
  if (dateWordLists.containsKey(name)) return name;
  if (name.startsWith("zh") && RegExp(r"Hant|TW|HK|MO").hasMatch(name)) return "zh_Hant";
  String language = switch (name.split("_").first) {
    "nb" || "nn" => "no",
    "iw" => "he",
    "in" => "id",
    "tl" => "fil",
    String code => code,
  };
  return dateWordLists.containsKey(language) ? language : null;
}

// The countries where each language is a main one, so that a bank there can print dates in it. English is always
// read, and the languages of a part of a country aren't listed.
const Map<String, String> _countriesOf = {
  "fr": "FR BE CH LU MC CA MA TN DZ SN CI CM CD",
  "es": "ES MX AR CO CL PE VE EC GT CU BO DO HN PY SV NI CR PA UY PR",
  "zh": "CN SG",
  "zh_Hant": "TW HK MO",
  "hi": "IN",
  "ar": "SA AE EG IQ JO KW LB LY MA OM QA SY TN YE BH DZ SD PS",
  "pt": "BR",
  "pt_PT": "PT AO MZ CV",
  "ru": "RU BY KZ KG",
  "ja": "JP",
  "de": "DE AT CH LI LU",
  "ko": "KR",
  "tr": "TR CY",
  "it": "IT CH SM VA",
  "vi": "VN",
  "pl": "PL",
  "nl": "NL BE SR",
  "th": "TH",
  "cs": "CZ",
  "bn": "BD",
  "da": "DK",
  "fil": "PH",
  "fi": "FI",
  "el": "GR CY",
  "he": "IL",
  "hu": "HU",
  "id": "ID",
  "ms": "MY BN",
  "no": "NO",
  "fa": "IR AF",
  "ro": "RO MD",
  "sv": "SE FI",
  "uk": "UA",
  "ur": "PK",
  "sr": "RS BA ME",
  "sw": "TZ KE UG",
  "bg": "BG",
  "sk": "SK",
  "mk": "MK",
  "af": "ZA",
};

final RegExp _countryOfLocale = RegExp(r"[_-]([A-Z]{2})(?![A-Za-z])");

// Returns the main languages of a country, such as Romanian for "RO".
List<String> _languagesOfCountry(String? country) => [
      for (MapEntry<String, String> e in _countriesOf.entries)
        if (country != null && e.value.split(" ").contains(country)) e.key,
    ];

// Returns the languages to read dates in when the user picked none: the app's, English, those of the phone, and
// the main ones of the countries that the phone and the `currencies` of the accounts name. A currency code
// starts with its country, as in "ron". The euro has none.
List<String> defaultDateLanguages(
  String? locale, {
  Iterable<String> phoneLocales = const [],
  Iterable<String> currencies = const [],
}) =>
    {
      ?dateLanguageOf(locale),
      "en",
      for (String phone in phoneLocales) ?dateLanguageOf(phone),
      for (String phone in phoneLocales) ..._languagesOfCountry(_countryOfLocale.firstMatch(phone)?[1]),
      for (String currency in currencies)
        if (currency.length == 3) ..._languagesOfCountry(currency.substring(0, 2).toUpperCase()),
    }.toList();

// Returns the languages that appear in the most of `lists`.
List<String> mostCommonLanguages(Iterable<List<String>> lists) {
  Map<String, int> counts = {};
  for (String language in lists.expand((languages) => languages)) {
    counts[language] = (counts[language] ?? 0) + 1;
  }
  int most = counts.values.fold(0, (a, b) => a > b ? a : b);
  return [for (MapEntry<String, int> e in counts.entries) if (e.value == most) e.key];
}

final RegExp _notLetters = RegExp(r"[^\p{L}\p{M}]+", unicode: true);
final RegExp _numericDay = RegExp(r"(?<!\d)(?:\d{1,2}[./-]\d{1,2}[./-]\d{2,4}|\d{4}-\d{1,2}-\d{1,2})(?!\d)");

// Returns the languages that read the most of the days in `texts` which `words` doesn't, such as Romanian for
// "28 noi" when only English is read. Other month names in `texts`, such as one in a title, decide between
// languages that read the same days. A single day next to others that were read says nothing, because a street
// can be named after one.
List<String> languagesOfUnreadDays(Iterable<String> texts, DateWords words) {
  int read = 0;
  List<List<String>> unread = [];
  for (String text in texts) {
    String folded = foldDateText(text);
    if (_numericDay.hasMatch(folded) || words.dayIn(folded) != null) {
      read++;
    } else if (DateWords.every.dayIn(folded) case String day) {
      unread.add([
        for (String language in dateWordLists.keys)
          if (DateWords.of([language]).dayIn(day) != null) language,
      ]);
    }
  }
  if (unread.length < 2 && read > 0) return const [];
  List<String> best = mostCommonLanguages(unread);
  if (best.length < 2) return best;
  Set<String> printed = {for (String text in texts) ...foldDateText(text).split(_notLetters)};
  List<String> named = mostCommonLanguages([
    for (String word in printed)
      [
        for (String language in best)
          if (DateWords.of([language]).month(word) != null) language,
      ],
  ]);
  return named.isEmpty ? best : named;
}

// Greek letters lose their accents in capitals, and Turkish has an i without a dot.
const Map<String, String> _alsoFolded = {
  "ά": "α", "έ": "ε", "ή": "η", "ί": "ι", "ϊ": "ι", "ΐ": "ι", "ό": "ο", "ύ": "υ", "ϋ": "υ", "ΰ": "υ", "ώ": "ω", "ς": "σ",
  "ı": "i",
};
final RegExp _alsoFoldedLetters = RegExp("[${_alsoFolded.keys.join()}]");

// Returns `text` as the names of `DateWords` are written: in lower case, without diacritics.
String foldDateText(String text) => foldDiacritics(text.toLowerCase())
    .replaceAllMapped(_alsoFoldedLetters, (m) => _alsoFolded[m[0]!]!)
    .replaceAll(RegExp(r"[\u00A0\u202F]"), " ");

// Words between the parts of a date, such as "28 de diciembre de 2026", "2026 г." or "2026年12月28日".
const String _betweenParts = "of|de|del|di|den|r|г|р|年|日|년|일";

// The date words of the languages that one scan or one statement reads.
class DateWords {
  DateWords._(List<String> languages)
      : languages = List.unmodifiable(languages),
        _lists = [for (String language in languages) dateWordLists[language]!];

  // Returns the words of `languages`. Unknown languages are left out.
  factory DateWords.of(Iterable<String> languages) {
    List<String> known = {for (String l in languages) if (dateWordLists.containsKey(l)) l}.toList();
    return _made[known.join(",")] ??= DateWords._(known);
  }

  static final Map<String, DateWords> _made = {};

  // The words of all languages together, which tell that a text is a date in a language that isn't read.
  static final DateWords every = DateWords.of(dateWordLists.keys);

  final List<String> languages;
  final List<DateWordList> _lists;

  // Every folded form of a list of words, with its place from 1. The first language that has a form decides.
  static Map<String, int> _placesOf(Iterable<List<String>> lists) {
    Map<String, int> places = {};
    for (List<String> words in lists) {
      for (int i = 0; i < words.length; i++) {
        for (String form in words[i].split("|")) {
          places.putIfAbsent(foldDateText(form), () => i + 1);
        }
      }
    }
    return places;
  }

  static String _anyOf(Iterable<String> forms) {
    List<String> sorted = {for (String f in forms) RegExp.escape(f)}.toList()..sort((a, b) => b.length.compareTo(a.length));
    // A list without words matches nothing.
    return sorted.isEmpty ? r"(?!)" : sorted.join("|");
  }

  static List<String> _forms(Iterable<String> words) =>
      [for (String w in words) for (String form in w.split("|")) foldDateText(form)];

  late final Map<String, int> _months = _placesOf(_lists.map((l) => l.months));
  late final Map<String, int> _weekdays = _placesOf(_lists.map((l) => l.weekdays));
  late final Set<String> _today = _forms(_lists.map((l) => l.today)).toSet();
  late final Set<String> _yesterday = _forms(_lists.map((l) => l.yesterday)).toSet();
  late final Set<String> _dayBefore = _forms(_lists.map((l) => l.dayBefore).nonNulls).toSet();

  // Return the month or the weekday, from 1, that a folded name stands for.
  int? month(String folded) => _months[folded];
  int? weekday(String folded) => _weekdays[folded];
  // Returns how many days ago a folded relative word means.
  int daysAgo(String folded) => _today.contains(folded) ? 0 : _dayBefore.contains(folded) ? 2 : 1;

  static const String _start = r"(?<![\p{L}\p{M}\d])";
  static const String _end = r"(?![\p{L}\p{M}\d])";
  late final String _month = _anyOf(_months.keys);

  // These patterns read folded text. Groups of `dayMonth`: day, month name, year. Of `monthDay`: year before
  // the month, month name, day, year after it.
  late final RegExp weekdays = RegExp("$_start(${_anyOf(_weekdays.keys)})$_end[.,]?", unicode: true);
  late final RegExp relative = RegExp("$_start(${_anyOf([..._today, ..._yesterday, ..._dayBefore])})$_end", unicode: true);
  late final RegExp dayMonth = RegExp(
    "(?<!\\d)(\\d{1,2})(?:st|nd|rd|th|er|e|\u00BA|\u00AA|\u00B0)?[.]?[\\s/-]*(?:(?:$_betweenParts)\\s+)?($_month)[.\u05F3\u0970']?"
    "(?:[\\s,\u060C/-]*(?:(?:$_betweenParts)\\s+)?(\\d{4}))?$_end",
    unicode: true,
  );
  late final RegExp monthDay = RegExp(
    "(?:(?<!\\d)(\\d{4})[.]?\\s*(?:$_betweenParts)?\\s*|$_start)($_month)[.\u05F3\u0970']?\\s*"
    "(\\d{1,2})(?:st|nd|rd|th)?(?:\\s*[,\u060C]?\\s*(\\d{4}))?(?![\\d:])",
    unicode: true,
  );
  late final RegExp loneMonth = RegExp("^(?:$_month)[.\u05F3\u0970']?\$");
  late final RegExp monthOfYear =
      RegExp("^(?:(?:$_month)[.\u05F3\u0970']?,?\\s+(?:(?:$_betweenParts)\\s+)?(?:19|20)\\d{2}|(?:19|20)\\d{2}[.\\s年년]*(?:$_month))[\\s.]*(?:$_betweenParts)?[.]?\$");
  static final RegExp fillers = RegExp("$_start(?:$_betweenParts)$_end|[年月日년월일]", unicode: true);

  // The month names as a text prints them, from January to December, one list for each language and form. They
  // are in lower case, and keep their diacritics.
  late final List<List<String>> monthForms = [
    for (DateWordList list in _lists)
      for (int form = 0; form < _formsIn(list.months); form++)
        [
          for (String month in list.months)
            () {
              List<String> forms = month.toLowerCase().split("|");
              return forms[form < forms.length ? form : forms.length - 1];
            }(),
        ],
  ];

  static int _formsIn(List<String> months) =>
      months.map((m) => m.split("|").length).reduce((a, b) => a > b ? a : b);

  late final RegExp _anyWord = RegExp(
    "$_start(?:($_month)|(${_anyOf(_weekdays.keys)}))$_end[.\u05F3\u0970']?",
    unicode: true,
  );

  // Returns the first day with a month name in folded text, as it is printed there.
  String? dayIn(String folded) => (dayMonth.firstMatch(folded) ?? monthDay.firstMatch(folded))?[0];

  static final RegExp _time = RegExp(r"\d{1,2}:\d{2}");

  // Returns whether `text` can only be a day: a day with a month name, or a word for today or yesterday with a
  // time. Such a word alone can be a name, such as Leo, which is Swahili for today.
  bool namesDay(String text) {
    String folded = foldDateText(text);
    return dayIn(folded) != null || (relative.hasMatch(folded) && _time.hasMatch(folded));
  }

  static const List<String> _englishMonths = [
    "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
  ];

  // Returns a printed date with its month in English, short or in full as it was, and without weekdays, so that
  // one set of patterns reads every language. Text without such a word comes back as it is.
  String toEnglish(String text) {
    String folded = foldDateText(text);
    // Folding that changes the length would move the matches.
    if (folded.length != text.length || !_anyWord.hasMatch(folded)) return text;
    Set<String> full = {for (DateWordList l in _lists) for (String m in l.months) foldDateText(m.split("|").first)};
    String english = folded.replaceAllMapped(_anyWord, (m) {
      int? month = m[1] == null ? null : _months[m[1]!];
      if (month == null) return "";
      String name = _englishMonths[month - 1];
      return full.contains(m[1]) ? name : name.substring(0, 3);
    });
    return english
        .replaceAll(fillers, " ")
        .replaceAll(RegExp(r"^[\s,.]+|[\s,.]+$"), "")
        .replaceAll(RegExp(r"(?<=\d)[.](?=\s*[A-Z])"), "")
        .replaceAll(RegExp(r"\s+"), " ");
  }
}
