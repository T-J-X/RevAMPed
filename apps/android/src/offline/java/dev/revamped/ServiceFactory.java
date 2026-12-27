package dev.revamped;

/** A deliberately network-free build. No provider adapter or internet permission is packaged. */
final class ServiceFactory {
    static ConnectedServices create(RevAMPed app) { return null; }
}
