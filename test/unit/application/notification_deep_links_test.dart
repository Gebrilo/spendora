import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/providers/notification_providers.dart';
import 'package:spendora/application/services/background/scan_job.dart';
import 'package:spendora/application/services/notifications/fake_notification_service.dart';
import 'package:spendora/application/services/notifications/notification_deep_links.dart';
import 'package:spendora/application/services/notifications/summary_scheduler.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

void main() {
  group('resolveNotificationDeepLink', () {
    test('accepts every link the app actually emits', () async {
      // The point of this test, and the reason it reaches for the real emitters
      // instead of restating four strings. `resolveNotificationDeepLink` is an
      // allow-list, and an allow-list's failure mode is silence: add a
      // notification with a new destination, forget to widen the list, and the
      // only symptom is that tapping it does nothing. Nobody writes a test for
      // a link they forgot about, so this asserts on the values the shipping
      // code produces rather than on a copy of them.
      final FakeNotificationService notifications = FakeNotificationService();
      await notifications.init();
      await SummaryScheduler(notifications)
          .reschedule(UserPreferences.defaults());

      final List<String?> emitted = <String?>[
        // The weekly recap and the month-start reminder. Taken from the
        // scheduler because their copy is private to it.
        for (final call in notifications.scheduleCalls)
          call.notification.deepLink,
        // A budget threshold alert, for one specific envelope.
        envelopeDeepLink('7c9e6679-7425-40de-944b-e07fc1f90ae7'),
        // A detected salary.
        envelopesDeepLink,
        // A sweep that left transactions needing review.
        reviewInboxDeepLink,
      ];

      expect(
        emitted,
        hasLength(5),
        reason: 'a link was added or removed — update this list',
      );
      for (final String? link in emitted) {
        expect(
          resolveNotificationDeepLink(link),
          link,
          reason: '$link is emitted but would not route',
        );
      }
    });

    test('accepts an envelope link with an id', () {
      expect(
        resolveNotificationDeepLink('/envelopes/abc-123'),
        '/envelopes/abc-123',
      );
    });

    test('trims surrounding whitespace', () {
      expect(resolveNotificationDeepLink('  /insights  '), '/insights');
    });

    test('rejects nothing to route', () {
      expect(resolveNotificationDeepLink(null), isNull);
      expect(resolveNotificationDeepLink(''), isNull);
      expect(resolveNotificationDeepLink('   '), isNull);
    });

    test('rejects a route the app does not emit', () {
      // The case this exists for: a payload written by an older release whose
      // route has since been renamed. Android hands back whatever it stored,
      // and `GoRouter.go` on an unknown path shows its error page — a red
      // screen, in a budgeting app, in response to a tap the user meant.
      expect(resolveNotificationDeepLink('/settings'), isNull);
      expect(resolveNotificationDeepLink('/envelopes-old'), isNull);
      expect(resolveNotificationDeepLink('not-a-route'), isNull);
    });

    test('rejects an envelope link with no id', () {
      expect(resolveNotificationDeepLink('/envelopes/'), isNull);
    });

    test('rejects anything reaching past one path segment', () {
      // `/envelopes/` is a prefix match, so without the segment check these
      // would each be accepted and handed to the router as an envelope id.
      expect(resolveNotificationDeepLink('/envelopes/../settings'), isNull);
      expect(resolveNotificationDeepLink('/envelopes/a/b'), isNull);
    });

    test('rejects a query string or a fragment', () {
      // The exact-match links are rejected by the allow-list whether or not
      // the query check exists, so on their own they prove nothing about it.
      expect(resolveNotificationDeepLink('/insights?x=1'), isNull);
      expect(resolveNotificationDeepLink('/envelopes#top'), isNull);

      // This is the case that needs the check. `/envelopes/<id>` is a prefix
      // match, so without it the id is simply `abc?x=1` -- one segment, no
      // slash -- and the whole string is handed to the router as a route.
      expect(resolveNotificationDeepLink('/envelopes/abc?x=1'), isNull);
      expect(resolveNotificationDeepLink('/envelopes/abc#top'), isNull);
    });
  });
  group('NotificationDeepLinkQueue', () {
    ProviderContainer container() {
      final ProviderContainer c = ProviderContainer();
      addTearDown(c.dispose);
      return c;
    }

    test('holds a link pushed before anything is listening', () {
      // The reason this is a queue and not a stream, and the case that breaks
      // cold start if it regresses. Tapping a notification while the app is
      // dead launches it, and the tap is reported from inside notification
      // init() -- which can finish before SpendoraApp has built a router to
      // receive it. A stream would deliver that to nobody.
      final ProviderContainer c = container();
      c.read(notificationDeepLinkProvider.notifier).push('/insights');

      expect(c.read(notificationDeepLinkProvider), '/insights');
    });

    test('take clears it, so a rebuild does not navigate twice', () {
      final ProviderContainer c = container();
      c.read(notificationDeepLinkProvider.notifier).push('/insights');

      expect(c.read(notificationDeepLinkProvider.notifier).take(), '/insights');
      expect(c.read(notificationDeepLinkProvider.notifier).take(), isNull);
      expect(c.read(notificationDeepLinkProvider), isNull);
    });

    test('keeps the newest of two taps', () {
      final ProviderContainer c = container();
      c.read(notificationDeepLinkProvider.notifier).push('/insights');
      c.read(notificationDeepLinkProvider.notifier).push(reviewInboxDeepLink);

      // Two taps before anything routes is one person changing their mind, not
      // a backlog to replay.
      expect(c.read(notificationDeepLinkProvider), reviewInboxDeepLink);
    });

    test('ignores a payload that does not name a route', () {
      // Validated on the way in, so an unroutable payload never becomes
      // pending state that something later has to defend against.
      final ProviderContainer c = container();
      c.read(notificationDeepLinkProvider.notifier).push('/gone-in-v2');
      c.read(notificationDeepLinkProvider.notifier).push(null);
      c.read(notificationDeepLinkProvider.notifier).push('');

      expect(c.read(notificationDeepLinkProvider), isNull);
    });

    test('a rejected payload does not erase a good one already queued', () {
      final ProviderContainer c = container();
      c.read(notificationDeepLinkProvider.notifier).push('/insights');
      c.read(notificationDeepLinkProvider.notifier).push('/gone-in-v2');

      expect(c.read(notificationDeepLinkProvider), '/insights');
    });
  });
}
