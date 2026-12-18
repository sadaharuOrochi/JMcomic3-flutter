/// Offline-first switches for this fork.
///
/// The whole app is meant to run without a stable network: cached data is shown
/// first and the backend is only used to refresh it in the background.
library;

/// This build always runs as a guest: no sign-in round trip at startup, no
/// JWT-gated backend calls. Favorites are implemented locally instead.
const bool fkGuestOnly = true;
