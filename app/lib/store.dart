import 'package:flutter/services.dart' show appFlavor;

/// True in the Google Play build (`flutter build appbundle --flavor play`). Play forbids an app
/// that updates itself, and that build ships without the near-a-store reminders (background
/// location). `github` (the default flavor, and the web app) has everything.
///
/// A compile-time constant, so what sits behind `!isPlayStore` is left out of the Play binary.
const isPlayStore = appFlavor == 'play';

/// Whether the app offers anything that sends photos or text to ChatGPT. Not in the Play build: Play wants
/// in-app reporting for AI-generated content, and the ChatGPT sign-in is not one OpenAI offers to other apps.
const aiFeatures = !isPlayStore;

/// Securo is the household's own self-hosted finance app; nothing about it belongs in the Play build.
const securoFeatures = !isPlayStore;

/// The public pages the app links to.
const privacyUrl = 'https://www.jazzproxy.com/kasita/privacy/';
const termsUrl = 'https://www.jazzproxy.com/kasita/terms/';
const deleteAccountUrl = 'https://www.jazzproxy.com/kasita/delete-account/';
const supportEmail = 'support@jazzproxy.com';
