import 'package:web/web.dart' as web;

class OfficialShopTab {
  OfficialShopTab() : _tab = web.window.open('about:blank', '_blank') {
    final tab = _tab;
    if (tab == null) throw StateError('浏览器阻止了新标签页');
    tab.opener = null;
  }

  final web.Window? _tab;

  Future<bool> open(Uri url) async {
    final tab = _tab;
    if (tab == null || tab.closed) return false;
    tab.location.replace(url.toString());
    return true;
  }

  void cancel() => _tab?.close();
}
