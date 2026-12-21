import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

const supportsMcpReload = true;
const _key = 'shinen.developer.mcp.session';

Map<String, dynamic>? readMcpSession() {
  try {
    final raw = web.window.sessionStorage.getItem(_key);
    return raw == null
        ? null
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  } on Object {
    return null;
  }
}

void saveMcpSession(Map<String, dynamic>? session) {
  try {
    if (session == null) {
      web.window.sessionStorage.removeItem(_key);
    } else {
      web.window.sessionStorage.setItem(_key, jsonEncode(session));
    }
  } on Object {
    // Browsers can disable tab-scoped storage. Pairing still works in memory.
  }
}

void reloadMcpPage() => web.window.location.reload();

String get pageState => web.document.visibilityState;

// Keep a paired tab eligible to serve local calls while it is in the
// background. The shared lock never blocks another Shinen tab.
void Function() watchConnection(void Function() wake) {
  final released = Completer<void>();
  final listener = ((web.Event event) {
    if (event.type == 'online' || !web.document.hidden) wake();
  }).toJS;
  web.window.addEventListener('online', listener);
  web.document.addEventListener('visibilitychange', listener);
  web.document.addEventListener('resume', listener);
  Future<void> hold() async {
    try {
      await web.window.navigator.locks.request(
        'shinen-mcp-session',
        web.LockOptions(mode: 'shared'),
        ((web.Lock? lock) => released.future.toJS).toJS,
      ).toDart;
    } on Object {
      // Restricted browser contexts can still use long polling.
    }
  }
  unawaited(hold());
  return () {
    web.window.removeEventListener('online', listener);
    web.document.removeEventListener('visibilitychange', listener);
    web.document.removeEventListener('resume', listener);
    released.complete();
  };
}
