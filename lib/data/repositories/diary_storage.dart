export 'diary_storage_backend.dart';
export 'diary_storage_stub.dart'
    if (dart.library.io) 'diary_storage_io.dart'
    if (dart.library.html) 'diary_storage_web.dart';
