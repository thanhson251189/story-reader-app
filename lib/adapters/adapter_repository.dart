import 'package:flutter/foundation.dart';

import '../core/models.dart';

class AdapterRepository extends ChangeNotifier {
  final Map<String, SourceAdapter> _byDomain = {};

  AdapterRepository(List<SourceAdapter> adapters) {
    mergeRemote(adapters, notify: false);
  }

  void mergeRemote(List<SourceAdapter> remote, {bool notify = true}) {
    var changed = false;
    for (final a in remote) {
      final existing = _byDomain[a.domain];
      if (existing == null || a.version >= existing.version) {
        _byDomain[a.domain] = a;
        changed = true;
      }
    }
    if (changed && notify) notifyListeners();
  }

  void remove(String domain) {
    if (_byDomain.remove(domain) != null) notifyListeners();
  }

  SourceAdapter? forUrl(String url) {
    for (final a in _byDomain.values) {
      if (a.matches(url)) return a;
    }
    return null;
  }

  List<SourceAdapter> get all => _byDomain.values.toList();
}
