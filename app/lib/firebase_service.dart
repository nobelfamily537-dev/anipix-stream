import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

/// Web client id of the shared Firebase project (needed for Google idToken).
const String kGoogleWebClientId =
    '335752338771-53ltp3lmdqdm6rdl43b55aupeic0ugkb.apps.googleusercontent.com';

/// Admin account — never charged coins, sees the admin console.
const String kAdminEmail = 'animeloverclipedits@gmail.com';

/// Firebase accounts + per-user plan/usage.
///
/// Everything is wrapped so the app keeps working on the local store if
/// Firebase is not reachable (offline, no config, etc).
class FirebaseService {
  static bool ready = false;

  static FirebaseAuth? get _auth => ready ? FirebaseAuth.instance : null;
  static FirebaseFirestore? get _db => ready ? FirebaseFirestore.instance : null;

  static String get uid => _auth?.currentUser?.uid ?? '';
  static String get email => _auth?.currentUser?.email ?? '';
  static bool get signedIn => _auth?.currentUser != null;

  static String get displayName => _auth?.currentUser?.displayName ?? '';

  static String get photoUrl => _auth?.currentUser?.photoURL ?? '';

  static bool get isAdmin =>
      (email.toLowerCase() == kAdminEmail) ||
      ((_auth?.currentUser?.email ?? '').toLowerCase() == kAdminEmail);

  /// Returns null on success, or an error message.
  static Future<String?> signUp(String name, String mail, String pass) async {
    final a = _auth;
    if (a == null) return 'Firebase not ready';
    try {
      final cred = await a.createUserWithEmailAndPassword(email: mail.trim(), password: pass);
      final user = cred.user;
      if (user != null) {
        await user.updateDisplayName(name.trim());
        try {
          await _db?.collection('users').doc(user.uid).set({
            'name': name.trim(),
            'email': mail.trim().toLowerCase(),
            'plan': 'basic',
            'planUntil': null,
            'createdAt': FieldValue.serverTimestamp(),
            'dailyDate': '',
            'dailyCount': 0,
          });
        } catch (_) {}
      }
      return null;
    } on FirebaseAuthException catch (e) {
      return _msg(e);
    } catch (e) {
      return 'Signup failed: $e';
    }
  }

  /// Same Google account as the wallpaper app -> same UID -> same coins.
  static Future<String?> signInWithGoogle() async {
    final a = _auth;
    if (a == null) return 'Firebase not ready';
    try {
      final g = GoogleSignIn(scopes: const ['email'], serverClientId: kGoogleWebClientId);
      final account = await g.signIn();
      if (account == null) return 'cancelled';
      final auth = await account.authentication;
      final cred = GoogleAuthProvider.credential(
        accessToken: auth.accessToken,
        idToken: auth.idToken,
      );
      final user = await a.signInWithCredential(cred);
      final u = user.user;
      if (u != null) {
        try {
          await _db?.collection('users').doc(u.uid).set({
            'name': u.displayName ?? '',
            'email': u.email ?? '',
            'createdAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        } catch (_) {}
      }
      return null;
    } catch (e) {
      final t = e.toString();
      if (t.contains('ApiException: 10') || t.contains('DEVELOPER_ERROR')) {
        return 'Setup error 10: Firebase mein SHA-1 match nahi kar raha.';
      }
      if (t.contains('ApiException: 12500')) {
        return 'Google Sign-In configure nahi hai (Firebase console check karo).';
      }
      if (t.contains('network')) {
        return 'Internet issue — dobara try karo.';
      }
      return 'Google sign-in failed: ${t.length > 160 ? t.substring(0, 160) : t}';
    }
  }

  static Future<String?> signIn(String mail, String pass) async {
    final a = _auth;
    if (a == null) return 'Firebase not ready';
    try {
      await a.signInWithEmailAndPassword(email: mail.trim(), password: pass);
      return null;
    } on FirebaseAuthException catch (e) {
      return _msg(e);
    } catch (e) {
      return 'Sign in failed: $e';
    }
  }

  static Future<void> signOut() async {
    try {
      await _auth?.signOut();
    } catch (_) {}
  }

  /// {plan, planUntil, dailyCount, dailyDate}
  static Future<Map<String, dynamic>> profile() async {
    final db = _db;
    final id = uid;
    if (db == null || id.isEmpty) return {};
    try {
      final doc = await db.collection('users').doc(id).get();
      return doc.data() ?? {};
    } catch (_) {
      return {};
    }
  }

  /// Name / photo the user chose in the app.
  static Future<bool> updateProfileFields({String? name, String? photo}) async {
    final db = _db;
    final a = _auth;
    final id = uid;
    if (db == null || id.isEmpty) return false;
    try {
      final data = <String, dynamic>{};
      if (name != null) data['name'] = name;
      if (photo != null) data['photo'] = photo;
      if (data.isEmpty) return true;
      await db.collection('users').doc(id).set(data, SetOptions(merge: true));
      if (name != null && a?.currentUser != null) {
        try {
          await a!.currentUser!.updateDisplayName(name);
        } catch (_) {}
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Episode id -> millis when it was unlocked (free for 24h).
  static Map<String, int> unlocksOf(Map<String, dynamic> prof) {
    final raw = prof['unlocks'];
    if (raw is! Map) return {};
    final out = <String, int>{};
    raw.forEach((k, v) {
      if (v is num) out[k.toString()] = v.toInt();
    });
    return out;
  }

  static bool isUnlocked(Map<String, dynamic> prof, String episodeId) {
    final at = unlocksOf(prof)[episodeId];
    if (at == null) return false;
    return DateTime.now().millisecondsSinceEpoch - at < 24 * 60 * 60 * 1000;
  }

  static Future<void> markUnlocked(Map<String, dynamic> prof, String episodeId) async {
    final db = _db;
    final id = uid;
    if (db == null || id.isEmpty) return;
    final map = unlocksOf(prof);
    map[episodeId] = DateTime.now().millisecondsSinceEpoch;
    /* keep the map small */
    final keep = map.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final trimmed = <String, int>{};
    for (final e in keep.take(60)) {
      trimmed[e.key] = e.value;
    }
    try {
      await db.collection('users').doc(id).update({'unlocks': trimmed});
    } catch (_) {}
  }

  /// Current coin balance (plain read — no listener, saves reads).
  static Future<int> coins() async {
    final p = await profile();
    return (p['coins'] as num?)?.toInt() ?? 0;
  }

  /// Spends [amount] coins. Returns the new balance, or null on failure.
  static Future<int?> spendCoins(int amount) async {
    final db = _db;
    final id = uid;
    if (db == null || id.isEmpty) return null;
    try {
      final ref = db.collection('users').doc(id);
      final doc = await ref.get();
      final have = (doc.data()?['coins'] as num?)?.toInt() ?? 0;
      if (have < amount) return null;
      final next = have - amount;
      await ref.update({'coins': next});
      return next;
    } catch (_) {
      return null;
    }
  }

  /// Counts one episode for today. Returns the new count.
  static Future<int> bumpDaily() async {
    final db = _db;
    final id = uid;
    if (db == null || id.isEmpty) return 0;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    try {
      final ref = db.collection('users').doc(id);
      final doc = await ref.get();
      final data = doc.data() ?? {};
      final sameDay = (data['dailyDate'] ?? '') == today;
      final next = sameDay ? ((data['dailyCount'] as num?)?.toInt() ?? 0) + 1 : 1;
      await ref.set({
        'dailyDate': today,
        'dailyCount': next,
      }, SetOptions(merge: true));
      return next;
    } catch (_) {
      return 0;
    }
  }

  static Future<int> dailyCount() async {
    final p = await profile();
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if ((p['dailyDate'] ?? '') != today) return 0;
    return (p['dailyCount'] as num?)?.toInt() ?? 0;
  }

  static String _msg(FirebaseAuthException e) {
    switch (e.code) {
      case 'email-already-in-use':
        return 'This email is already registered. Try signing in.';
      case 'invalid-email':
        return 'That email address looks wrong.';
      case 'weak-password':
        return 'Password is too weak (6+ characters).';
      case 'user-not-found':
        return 'No account with that email.';
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect password.';
      case 'too-many-requests':
        return 'Too many attempts. Try again in a few minutes.';
      case 'network-request-failed':
        return 'No internet connection.';
      default:
        return e.message ?? e.code;
    }
  }
}
