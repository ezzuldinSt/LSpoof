#import "LocationSpoofer.h"
#import "PersistenceManager.h"
#import "OverlayWindow.h"
#import "SessionController.h"
#import "LSScheduler.h"
#import "LSRecorder.h"
#import "LSRoads.h"

__attribute__((constructor(101)))
static void LSDylibInit(void) {
    [PersistenceManager loadEarly];
    (void)[LSSessionController shared];
    [LocationSpoofer installHooks];

    dispatch_async(dispatch_get_main_queue(), ^{
        [LSOverlayManager install];
        // Before the scheduler, which may start a route of its own.
        [LSSessionController.shared restorePersistedRoute];
        [LSScheduler.shared activate];
        // A recording that was running when the app last quit waits to be continued or saved.
        [LSRecorder.shared restore];
        // A playing route looks up its roads and the traffic by itself, also a scheduled one.
        [LSRoads.shared activate];
    });
}
