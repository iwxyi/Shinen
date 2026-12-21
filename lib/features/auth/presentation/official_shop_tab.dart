import 'package:url_launcher/url_launcher.dart';

class OfficialShopTab {
  Future<bool> open(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  void cancel() {}
}
