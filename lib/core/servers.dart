import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String serversPreferenceKey = "polaris_servers";

// The server to reconnect to on startup.
const String lastHostPreferenceKey = "polaris_server_url";

// Keys used before servers were saved as a list. Read once to migrate, then removed.
const String legacyAuthHostPreferenceKey = "polaris_auth_host";
const String legacyTokenPreferenceKey = "polaris_auth_token";
const String legacyUsernamePreferenceKey = "polaris_auth_username";

class SavedServer {
  final String url;
  final String? name;
  final String? username;
  final String? token;
  final DateTime lastUsed;

  const SavedServer({required this.url, this.name, this.username, this.token, required this.lastUsed});

  bool get hasCredentials => (token?.isNotEmpty ?? false) && (username?.isNotEmpty ?? false);

  String get label {
    final customName = name?.trim();
    if (customName != null && customName.isNotEmpty) {
      return customName;
    }
    return displayHost(url);
  }

  SavedServer copyWith({
    String? name,
    bool clearName = false,
    String? username,
    String? token,
    bool clearToken = false,
    DateTime? lastUsed,
  }) {
    return SavedServer(
      url: url,
      name: clearName ? null : (name ?? this.name),
      username: username ?? this.username,
      token: clearToken ? null : (token ?? this.token),
      lastUsed: lastUsed ?? this.lastUsed,
    );
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        if (name != null) 'name': name,
        if (username != null) 'username': username,
        if (token != null) 'token': token,
        'lastUsed': lastUsed.millisecondsSinceEpoch,
      };

  static SavedServer? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final url = json['url'];
    if (url is! String || url.isEmpty) {
      return null;
    }
    final lastUsed = json['lastUsed'];
    return SavedServer(
      url: url,
      name: json['name'] as String?,
      username: json['username'] as String?,
      token: json['token'] as String?,
      lastUsed: DateTime.fromMillisecondsSinceEpoch(lastUsed is int ? lastUsed : 0),
    );
  }
}

// "http://music.local:5050" -> "music.local:5050"
String displayHost(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) {
    return url;
  }
  final path = uri.path == '/' ? '' : uri.path;
  return uri.hasPort ? '${uri.host}:${uri.port}$path' : '${uri.host}$path';
}

// The servers this device has connected to, with the login for each, most recently used first.
class Store extends ChangeNotifier {
  final Map<String, SavedServer> _servers = {};
  // Completes once the saved list has been read from storage. Loading starts right away.
  late final Future<void> ready;

  Store() {
    ready = _load();
  }

  List<SavedServer> get servers {
    final list = _servers.values.toList();
    list.sort((a, b) => b.lastUsed.compareTo(a.lastUsed));
    return list;
  }

  SavedServer? find(String? url) => url == null ? null : _servers[url];

  // Adds the server if it is new and marks it as the most recently used.
  Future<void> remember(String url) async {
    await ready;
    final existing = _servers[url];
    _servers[url] = existing?.copyWith(lastUsed: DateTime.now()) ?? SavedServer(url: url, lastUsed: DateTime.now());
    await _save();
  }

  Future<void> saveCredentials(String url, String username, String token) async {
    await ready;
    final existing = _servers[url] ?? SavedServer(url: url, lastUsed: DateTime.now());
    _servers[url] = existing.copyWith(username: username, token: token);
    await _save();
  }

  // Keeps the server and its username, but the next connection will ask for the password.
  Future<void> forgetCredentials(String url) async {
    await ready;
    final existing = _servers[url];
    if (existing == null || existing.token == null) {
      return;
    }
    _servers[url] = existing.copyWith(clearToken: true);
    await _save();
  }

  Future<void> rename(String url, String? name) async {
    await ready;
    final existing = _servers[url];
    if (existing == null) {
      return;
    }
    final trimmed = name?.trim();
    _servers[url] =
        (trimmed == null || trimmed.isEmpty) ? existing.copyWith(clearName: true) : existing.copyWith(name: trimmed);
    await _save();
  }

  Future<void> remove(String url) async {
    await ready;
    if (_servers.remove(url) != null) {
      await _save();
    }
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(serversPreferenceKey);
    if (stored != null) {
      try {
        final decoded = jsonDecode(stored);
        if (decoded is List) {
          for (final entry in decoded) {
            final server = SavedServer.fromJson(entry);
            if (server != null) {
              _servers[server.url] = server;
            }
          }
        }
      } catch (e) {
        developer.log('Could not read saved servers', error: e);
      }
    }
    await _migrateLegacy(prefs);
    notifyListeners();
  }

  // Earlier versions kept one server URL and one login. Carry them over so nobody has to log in again.
  Future<void> _migrateLegacy(SharedPreferences prefs) async {
    final authHost = prefs.getString(legacyAuthHostPreferenceKey);
    final token = prefs.getString(legacyTokenPreferenceKey);
    final username = prefs.getString(legacyUsernamePreferenceKey);
    final lastHost = prefs.getString(lastHostPreferenceKey);
    if (authHost == null && token == null && username == null) {
      return;
    }

    if (authHost != null && authHost.isNotEmpty && _servers[authHost] == null) {
      _servers[authHost] = SavedServer(
        url: authHost,
        username: username,
        token: token,
        lastUsed: DateTime.fromMillisecondsSinceEpoch(authHost == lastHost ? 2 : 1),
      );
    }
    if (lastHost != null && lastHost.isNotEmpty && _servers[lastHost] == null) {
      _servers[lastHost] = SavedServer(url: lastHost, lastUsed: DateTime.fromMillisecondsSinceEpoch(2));
    }

    await _save(prefs);
    await prefs.remove(legacyAuthHostPreferenceKey);
    await prefs.remove(legacyTokenPreferenceKey);
    await prefs.remove(legacyUsernamePreferenceKey);
  }

  Future<void> _save([SharedPreferences? prefs]) async {
    prefs ??= await SharedPreferences.getInstance();
    await prefs.setString(serversPreferenceKey, jsonEncode(_servers.values.map((s) => s.toJson()).toList()));
    notifyListeners();
  }
}
