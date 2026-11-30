/// Guesses where a node is from its name, for the Earth mode globe.
///
/// Node names carry the location in many styles: "🇭🇰 香港 01",
/// "HK-IPLC-02", "Japan Tokyo", "美国洛杉矶 | 0.5x", "SG3". The lookup
/// tries, in order: a flag emoji, Chinese place names, English place
/// names, then upper-case ISO codes standing apart from other letters.
library;

class Region {
  const Region(this.code, this.zh, this.en, this.lat, this.lon, {this.zhWords = const [], this.enWords = const [], this.codes = const []});
  final String code;
  final String zh, en;
  final double lat, lon;
  final List<String> zhWords, enWords;

  /// Extra upper-case codes besides [code] (e.g. JPN, UK).
  final List<String> codes;

  @override
  String toString() => code;
}

const regions = <Region>[
  Region('HK', '香港', 'Hong Kong', 22.32, 114.17, zhWords: ['香港', '港'], enWords: ['hong kong', 'hongkong'], codes: ['HKG']),
  Region('TW', '台湾', 'Taiwan', 25.03, 121.56, zhWords: ['台湾', '臺灣', '台北', '新北', '彰化', '台中', '高雄'], enWords: ['taiwan', 'taipei'], codes: ['TWN']),
  Region('MO', '澳门', 'Macau', 22.19, 113.54, zhWords: ['澳门', '澳門'], enWords: ['macau', 'macao'], codes: ['MAC']),
  Region('JP', '日本', 'Japan', 35.68, 139.69, zhWords: ['日本', '东京', '東京', '大阪', '埼玉', '名古屋', '福冈'], enWords: ['japan', 'tokyo', 'osaka'], codes: ['JPN']),
  Region('KR', '韩国', 'South Korea', 37.57, 126.98, zhWords: ['韩国', '韓國', '首尔', '春川'], enWords: ['korea', 'seoul'], codes: ['KOR']),
  Region('SG', '新加坡', 'Singapore', 1.35, 103.82, zhWords: ['新加坡', '狮城', '獅城'], enWords: ['singapore'], codes: ['SGP']),
  Region('US', '美国', 'United States', 39.5, -98.35,
      zhWords: ['美国', '美國', '美西', '美东', '洛杉矶', '圣何塞', '硅谷', '西雅图', '纽约', '芝加哥', '达拉斯', '凤凰城', '旧金山', '波特兰', '迈阿密', '亚特兰大', '拉斯维加斯', '弗里蒙特'],
      enWords: ['united states', 'america', 'los angeles', 'san jose', 'silicon valley', 'seattle', 'new york', 'chicago', 'dallas', 'phoenix', 'san francisco', 'portland', 'miami', 'atlanta', 'las vegas', 'fremont', 'ashburn'],
      codes: ['USA']),
  Region('CA', '加拿大', 'Canada', 45.42, -75.7, zhWords: ['加拿大', '多伦多', '温哥华', '蒙特利尔'], enWords: ['canada', 'toronto', 'vancouver', 'montreal'], codes: ['CAN']),
  Region('MX', '墨西哥', 'Mexico', 19.43, -99.13, zhWords: ['墨西哥'], enWords: ['mexico'], codes: ['MEX']),
  Region('BR', '巴西', 'Brazil', -23.55, -46.63, zhWords: ['巴西', '圣保罗'], enWords: ['brazil', 'sao paulo'], codes: ['BRA']),
  Region('AR', '阿根廷', 'Argentina', -34.6, -58.38, zhWords: ['阿根廷'], enWords: ['argentina'], codes: ['ARG']),
  Region('CL', '智利', 'Chile', -33.45, -70.67, zhWords: ['智利'], enWords: ['chile'], codes: ['CHL']),
  Region('GB', '英国', 'United Kingdom', 51.51, -0.13, zhWords: ['英国', '英國', '伦敦', '曼彻斯特'], enWords: ['united kingdom', 'britain', 'england', 'london', 'manchester'], codes: ['UK', 'GBR']),
  Region('IE', '爱尔兰', 'Ireland', 53.35, -6.26, zhWords: ['爱尔兰', '都柏林'], enWords: ['ireland', 'dublin'], codes: ['IRL']),
  Region('FR', '法国', 'France', 48.86, 2.35, zhWords: ['法国', '法國', '巴黎', '马赛'], enWords: ['france', 'paris', 'marseille'], codes: ['FRA']),
  Region('DE', '德国', 'Germany', 50.11, 8.68, zhWords: ['德国', '德國', '法兰克福', '柏林', '杜塞尔多夫'], enWords: ['germany', 'frankfurt', 'berlin', 'dusseldorf'], codes: ['DEU', 'GER']),
  Region('NL', '荷兰', 'Netherlands', 52.37, 4.9, zhWords: ['荷兰', '荷蘭', '阿姆斯特丹'], enWords: ['netherlands', 'holland', 'amsterdam'], codes: ['NLD']),
  Region('BE', '比利时', 'Belgium', 50.85, 4.35, zhWords: ['比利时'], enWords: ['belgium', 'brussels'], codes: ['BEL']),
  Region('CH', '瑞士', 'Switzerland', 47.37, 8.54, zhWords: ['瑞士', '苏黎世'], enWords: ['switzerland', 'zurich'], codes: ['CHE']),
  Region('AT', '奥地利', 'Austria', 48.21, 16.37, zhWords: ['奥地利', '维也纳'], enWords: ['austria', 'vienna'], codes: ['AUT']),
  Region('IT', '意大利', 'Italy', 45.46, 9.19, zhWords: ['意大利', '米兰', '罗马'], enWords: ['italy', 'milan', 'rome'], codes: ['ITA']),
  Region('ES', '西班牙', 'Spain', 40.42, -3.7, zhWords: ['西班牙', '马德里'], enWords: ['spain', 'madrid'], codes: ['ESP']),
  Region('PT', '葡萄牙', 'Portugal', 38.72, -9.14, zhWords: ['葡萄牙', '里斯本'], enWords: ['portugal', 'lisbon'], codes: ['PRT']),
  Region('SE', '瑞典', 'Sweden', 59.33, 18.07, zhWords: ['瑞典', '斯德哥尔摩'], enWords: ['sweden', 'stockholm'], codes: ['SWE']),
  Region('NO', '挪威', 'Norway', 59.91, 10.75, zhWords: ['挪威'], enWords: ['norway', 'oslo'], codes: ['NOR']),
  Region('FI', '芬兰', 'Finland', 60.17, 24.94, zhWords: ['芬兰', '赫尔辛基'], enWords: ['finland', 'helsinki'], codes: ['FIN']),
  Region('DK', '丹麦', 'Denmark', 55.68, 12.57, zhWords: ['丹麦'], enWords: ['denmark', 'copenhagen'], codes: ['DNK']),
  Region('PL', '波兰', 'Poland', 52.23, 21.01, zhWords: ['波兰', '华沙'], enWords: ['poland', 'warsaw'], codes: ['POL']),
  Region('UA', '乌克兰', 'Ukraine', 50.45, 30.52, zhWords: ['乌克兰', '基辅'], enWords: ['ukraine', 'kyiv', 'kiev'], codes: ['UKR']),
  Region('RU', '俄罗斯', 'Russia', 55.76, 37.62, zhWords: ['俄罗斯', '俄羅斯', '莫斯科', '伯力', '海参崴', '圣彼得堡', '新西伯利亚'], enWords: ['russia', 'moscow', 'khabarovsk', 'vladivostok', 'petersburg', 'novosibirsk'], codes: ['RUS']),
  Region('TR', '土耳其', 'Türkiye', 41.01, 28.98, zhWords: ['土耳其', '伊斯坦布尔'], enWords: ['turkey', 'turkiye', 'istanbul'], codes: ['TUR']),
  Region('IL', '以色列', 'Israel', 32.09, 34.78, zhWords: ['以色列'], enWords: ['israel'], codes: ['ISR']),
  Region('AE', '阿联酋', 'UAE', 25.2, 55.27, zhWords: ['阿联酋', '迪拜'], enWords: ['emirates', 'dubai'], codes: ['UAE', 'ARE']),
  Region('ID', '印度尼西亚', 'Indonesia', -6.2, 106.85, zhWords: ['印度尼西亚', '印尼', '雅加达'], enWords: ['indonesia', 'jakarta'], codes: ['IDN']),
  Region('IN', '印度', 'India', 19.08, 72.88, zhWords: ['印度', '孟买', '新德里'], enWords: ['india', 'mumbai', 'delhi'], codes: ['IND']),
  Region('PK', '巴基斯坦', 'Pakistan', 24.86, 67.0, zhWords: ['巴基斯坦'], enWords: ['pakistan'], codes: ['PAK']),
  Region('KZ', '哈萨克斯坦', 'Kazakhstan', 43.24, 76.89, zhWords: ['哈萨克斯坦', '哈萨克'], enWords: ['kazakhstan'], codes: ['KAZ']),
  Region('MN', '蒙古', 'Mongolia', 47.89, 106.91, zhWords: ['蒙古'], enWords: ['mongolia'], codes: ['MNG']),
  Region('TH', '泰国', 'Thailand', 13.76, 100.5, zhWords: ['泰国', '泰國', '曼谷'], enWords: ['thailand', 'bangkok'], codes: ['THA']),
  Region('VN', '越南', 'Vietnam', 10.82, 106.63, zhWords: ['越南', '胡志明', '河内'], enWords: ['vietnam', 'viet nam', 'hanoi'], codes: ['VNM']),
  Region('MY', '马来西亚', 'Malaysia', 3.14, 101.69, zhWords: ['马来西亚', '馬來西亞', '吉隆坡'], enWords: ['malaysia', 'kuala lumpur'], codes: ['MYS']),
  Region('PH', '菲律宾', 'Philippines', 14.6, 120.98, zhWords: ['菲律宾', '菲律賓', '马尼拉'], enWords: ['philippines', 'manila'], codes: ['PHL']),
  Region('KH', '柬埔寨', 'Cambodia', 11.56, 104.92, zhWords: ['柬埔寨', '金边'], enWords: ['cambodia'], codes: ['KHM']),
  Region('AU', '澳大利亚', 'Australia', -33.87, 151.21, zhWords: ['澳大利亚', '澳洲', '悉尼', '墨尔本'], enWords: ['australia', 'sydney', 'melbourne'], codes: ['AUS']),
  Region('NZ', '新西兰', 'New Zealand', -36.85, 174.76, zhWords: ['新西兰', '奥克兰'], enWords: ['new zealand', 'auckland'], codes: ['NZL']),
  Region('ZA', '南非', 'South Africa', -26.2, 28.05, zhWords: ['南非', '约翰内斯堡'], enWords: ['south africa', 'johannesburg'], codes: ['ZAF']),
  Region('EG', '埃及', 'Egypt', 30.04, 31.24, zhWords: ['埃及', '开罗'], enWords: ['egypt', 'cairo'], codes: ['EGY']),
  Region('NG', '尼日利亚', 'Nigeria', 6.52, 3.38, zhWords: ['尼日利亚'], enWords: ['nigeria', 'lagos'], codes: ['NGA']),
  Region('CN', '中国', 'China', 31.23, 121.47, zhWords: ['中国', '国内', '回国', '上海', '北京', '广州', '深圳', '杭州', '江苏', '浙江'], enWords: ['china', 'shanghai', 'beijing', 'guangzhou', 'shenzhen'], codes: ['CHN']),
];

final Map<String, Region> regionByCode = {for (final r in regions) r.code: r};

final _cache = <String, Region?>{};

/// The region a node name points at, or null when it says nothing usable.
Region? regionOf(String name) => _cache.containsKey(name) ? _cache[name] : (_cache[name] = _regionOf(name));

/// [regionOf], then the GeoIP country of [server] when it is an IP literal
/// (e.g. "usv6" on [2605:52c0::…]). [geoip] maps an IP to a country code.
Region? regionFor(String name, {String? server, String? Function(String ip)? geoip}) {
  final r = regionOf(name);
  if (r != null || server == null || geoip == null) return r;
  var ip = server.trim();
  if (ip.startsWith('[') && ip.endsWith(']')) ip = ip.substring(1, ip.length - 1);
  if (!RegExp(r'^[0-9a-fA-F:.]+$').hasMatch(ip) || !(ip.contains(':') || RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(ip))) return null;
  final cc = geoip(ip);
  return cc == null ? null : regionByCode[cc == 'UK' ? 'GB' : cc];
}

/// Lower-case codes are taken only when glued to a number or v4/v6
/// ("usv6", "hk01", "jp-2"); these are too common as words even then.
const _wordLikeLower = {'no', 'at', 'be', 'in', 'it', 'id', 'is', 'me', 'my', 'to', 'do', 'so', 'or', 'ca', 'de', 'es', 'il'};

Region? _regionOf(String name) {
  // 1. A flag: two regional indicator symbols.
  final runes = name.runes.toList();
  for (var i = 0; i + 1 < runes.length; i++) {
    final a = runes[i] - 0x1F1E6, b = runes[i + 1] - 0x1F1E6;
    if (a >= 0 && a < 26 && b >= 0 && b < 26) {
      final code = String.fromCharCodes([a + 65, b + 65]);
      final r = regionByCode[code == 'UK' ? 'GB' : code];
      if (r != null) return r;
      i++;
    }
  }
  // 2. Chinese words. Single-character aliases (港) only after every longer
  // word failed, so "澳门" never reads as something else.
  Region? weak;
  for (final r in regions) {
    for (final w in r.zhWords) {
      if (!name.contains(w)) continue;
      if (w.length > 1) return r;
      weak ??= r;
    }
  }
  if (weak != null) return weak;
  // 3. English words, as whole words.
  final lower = name.toLowerCase();
  for (final r in regions) {
    for (final w in r.enWords) {
      if (_wholeWord(lower, w)) return r;
    }
  }
  // 4. Upper-case codes not glued to other letters ("HK01", "[JP]", "US-LA").
  for (final r in regions) {
    for (final c in [if (!_wordLikeCodes.contains(r.code)) r.code, ...r.codes]) {
      if (_codeAt(name, c)) return r;
    }
  }
  // 5. Lower-case codes glued to digits or v4 / v6 ("usv6", "hk01", "sg-3").
  for (final r in regions) {
    final c = r.code.toLowerCase();
    if (_wordLikeLower.contains(c)) continue;
    if (RegExp('(?<![a-z])$c(?=[-_ ]?[0-9]|v[46](?![a-z]))').hasMatch(lower)) return r;
  }
  // 6. Standalone 2-letter country code as the entire node name ("us", "hk", "uk").
  final trimmed = lower.trim();
  if (trimmed.length == 2 && RegExp(r'^[a-z]{2}$').hasMatch(trimmed) && trimmed != 'no') {
    final code = trimmed.toUpperCase();
    final r = regionByCode[code == 'UK' ? 'GB' : code];
    if (r != null) return r;
  }
  return null;
}

/// Codes that are also everyday English words ("NO.1", "AT&T").
const _wordLikeCodes = {'NO', 'AT', 'BE'};

bool _isLetter(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122);

bool _wholeWord(String s, String w) {
  var i = s.indexOf(w);
  while (i >= 0) {
    final before = i == 0 || !_isLetter(s.codeUnitAt(i - 1));
    final end = i + w.length;
    final after = end >= s.length || !_isLetter(s.codeUnitAt(end));
    if (before && after) return true;
    i = s.indexOf(w, i + 1);
  }
  return false;
}

bool _codeAt(String s, String code) {
  var i = s.indexOf(code);
  while (i >= 0) {
    final before = i == 0 || !_isLetter(s.codeUnitAt(i - 1));
    final end = i + code.length;
    final after = end >= s.length || !_isLetter(s.codeUnitAt(end));
    if (before && after) return true;
    i = s.indexOf(code, i + 1);
  }
  return false;
}

/// Where "you" are on the globe: the locale's country if it is a known
/// region, else a point on the time zone's meridian.
({double lat, double lon}) homeGuess(String? countryCode, Duration utcOffset) {
  final r = countryCode == null ? null : regionByCode[countryCode.toUpperCase()];
  if (r != null) return (lat: r.lat, lon: r.lon);
  final lon = (utcOffset.inMinutes / 60 * 15).clamp(-180.0, 180.0);
  return (lat: 30.0, lon: lon);
}
