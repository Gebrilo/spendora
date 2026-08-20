/// Validation of the deep link carried by a tapped notification.
library;

/// The route a tapped notification should open, or null if [payload] is not a
/// link this app emits.
///
/// ## Why a payload is validated at all
///
/// The payload is a plain string that has been outside the app: Android stores
/// it with the scheduled alarm and hands it back on tap, potentially days or
/// weeks later and across app updates. Two of the four links are registered
/// with the OS *once* and re-posted by Android on a recurrence, so a payload can
/// outlive the release that wrote it. Handing whatever comes back straight to
/// `GoRouter.go` means a renamed or removed route shows the router's default
/// error page — a red screen, in a budgeting app, from a notification the user
/// tapped in good faith.
///
/// Returning null lets the caller ignore it, or fall back to opening the app on
/// its home screen, which is a strictly better answer than an error page.
///
/// ## Why an allow-list rather than asking the router
///
/// `GoRouter` can only answer "does this match" by attempting the navigation,
/// which is the thing being guarded against. The set of links this app emits is
/// four shapes wide and lives in three files; `notification_deep_links_test`
/// asserts every one of them resolves here by importing the real constants, so
/// a new notification whose link is not accepted fails a test rather than
/// reaching a user.
String? resolveNotificationDeepLink(String? payload) {
  if (payload == null) return null;

  final String link = payload.trim();
  if (link.isEmpty) return null;

  // Never a query string or a fragment: nothing this app emits has one, and
  // accepting them would widen what the allow-list below actually admits.
  if (link.contains('?') || link.contains('#')) return null;

  if (_exactRoutes.contains(link)) return link;

  // `/envelopes/<id>`, the only parameterised link. The id is a v4 UUID from
  // `EntityId`, but this deliberately does not check the format: the envelope
  // screen has to handle an id that no longer exists regardless — the envelope
  // may have been deleted between the alert and the tap — so validating the
  // shape here would only add a second, stricter answer to a question that is
  // already answered downstream. What matters is that it is one path segment
  // and not a traversal into some other route.
  const String prefix = '$_envelopes/';
  if (link.startsWith(prefix)) {
    final String id = link.substring(prefix.length);
    if (id.isNotEmpty && !id.contains('/')) return link;
  }

  return null;
}

const String _envelopes = '/envelopes';

/// The links that are complete routes on their own.
///
/// Kept in step with what is actually emitted by the test named above, not by
/// convention.
const Set<String> _exactRoutes = <String>{
  _envelopes,
  '/insights',
  '/transactions/review',
};
