// lib/services/liff_api.dart
import 'package:cocoa_supply/services/liff_service.dart';

/// The link page can also be opened from a link the bot sent in the chat
/// (no LIFF app needed): `/liff-link#t=<token>` says whose LINE it is, and
/// stands in for LIFF's ID token. Read once at start-up, before navigating
/// changes the address.
final String? chatLinkToken = _readChatLinkToken(Uri.base);

String? _readChatLinkToken(Uri uri) =>
    uri.fragment.startsWith('t=') && uri.fragment.length > 2 ? uri.fragment.substring(2) : null;

/// The LIFF SDK as the link page uses it, behind one object so LiffLoginBloc
/// can be tested without a browser. The real one forwards to liff_service.dart
/// (the browser's SDK on web, an empty stand-in elsewhere).
class LiffApi {
  const LiffApi();

  /// liff.init(), once per page (see liffInit).
  Future<void> init(String liffId) => chatLinkToken != null ? Future.value() : liffInit(liffId);

  bool get isLoggedIn => chatLinkToken != null || liffIsLoggedIn();

  /// null when LIFF has no ID token (not logged in, or no `openid` scope).
  String? get idToken => chatLinkToken ?? liffGetIDToken();

  /// Sends the whole page to LINE's login; it comes back with a `code`.
  void login() => liffLogin();
}
