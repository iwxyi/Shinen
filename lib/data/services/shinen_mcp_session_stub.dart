const supportsMcpReload = false;
Map<String, dynamic>? readMcpSession() => null;
void saveMcpSession(Map<String, dynamic>? session) {}
void reloadMcpPage() {}

String get pageState => 'native';
void Function() watchConnection(void Function() wake) => () {};
