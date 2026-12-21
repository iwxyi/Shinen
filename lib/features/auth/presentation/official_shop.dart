import 'package:flutter/material.dart';

import '../../../data/services/app_account_service.dart';
import 'official_shop_tab.dart'
    if (dart.library.js_interop) 'official_shop_tab_web.dart';

class OfficialShop {
  OfficialShop._();

  static bool _opening = false;

  static Future<void> open(
    ScaffoldMessengerState messenger, {
    required bool Function() canOpen,
  }) async {
    if (_opening || !canOpen()) return;
    _opening = true;
    OfficialShopTab? tab;
    var opened = false;
    try {
      // Open the browser tab during the tap, before the checkout request.
      tab = OfficialShopTab();
      final url = await const AppAccountService().createPurchaseSession();
      if (!canOpen()) return;
      opened = await tab.open(url);
      if (opened) return;
      throw StateError('无法打开商城');
    } on Object {
      if (messenger.mounted && canOpen()) {
        messenger.showSnackBar(
          const SnackBar(content: Text('暂时无法打开官方商城，请重试')),
        );
      }
    } finally {
      if (!opened) tab?.cancel();
      _opening = false;
    }
  }
}
