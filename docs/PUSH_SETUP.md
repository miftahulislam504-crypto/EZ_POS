# Push notifications

Push is off until you set it up. The app, the database and the in-app notification list work without it.

## What you need

1. A Firebase project with Cloud Messaging switched on.
2. Android: `google-services.json` in `android/app/` and the Google services Gradle plugin (run `flutterfire configure`, or follow
   the Firebase guide for Flutter). iOS: `GoogleService-Info.plist` and an APNs key uploaded in Firebase.
3. Build the phone apps with `--dart-define=PUSH_ENABLED=true`. The web build never uses push.

## Server side

```
supabase secrets set FCM_SERVICE_ACCOUNT='<the service account JSON from Firebase>' PUSH_WEBHOOK_SECRET='<a long random string>'
supabase functions deploy send-push --no-verify-jwt
```

Then in Supabase, Database > Webhooks: a webhook on INSERT into `public.notifications` that calls the `send-push` function with the
header `x-push-secret: <PUSH_WEBHOOK_SECRET>`. Optionally add a schedule that calls it every few minutes with `{"sweep": true}`; it only
sends what has not been sent yet.

## Who gets a push

The owner chooses in Settings > Alerts which alerts also send a push (the Push switch of each alert). The database decides the
people: the alert's audience, a person tied to one branch only gets what concerns that branch, and a device is never sent the same
notification twice. A phone token that Firebase reports as no longer valid is removed.

## Status

The database part (who is sent what) is tested. The app code and the Edge Function were not compiled or run: there was no Flutter
SDK, no Deno and no Firebase project in the build environment. Expect to adjust the Firebase native setup on the first device build.
