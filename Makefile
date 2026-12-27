ARCHS = arm64
TARGET = iphone:clang:16.5:16.0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = LocationSpoofer

LocationSpoofer_FILES = \
	Source/dylib_init.m \
	Source/LSHooking.m \
	Source/LocationSpoofer.m \
	Source/SessionController.m \
	Source/LSUI.m \
	Source/LSSettings.m \
	Source/LSSettingsViewController.m \
	Source/LSCoordinateEntryController.m \
	Source/LSPlaceSearchController.m \
	Source/RouteSimulator.m \
	Source/RouteGeometry.c \
	Source/LSLineArrows.c \
	Source/RouteMotion.c \
	Source/LSSpeed.c \
	Source/LSUnits.m \
	Source/LSSpeedView.m \
	Source/LSRealLocation.m \
	Source/LSPlaceNames.m \
	Source/LSRecordLog.c \
	Source/LSRecorder.m \
	Source/LSManoeuvre.c \
	Source/LSStick.c \
	Source/LSSteering.m \
	Source/LSStickView.m \
	Source/LSPlaceVisit.m \
	Source/LSRoute.m \
	Source/LSRouteArchive.m \
	Source/LSRoadMatch.c \
	Source/LSRoadData.m \
	Source/LSRoads.m \
	Source/LSRouteStore.m \
	Source/LSTrackCodec.c \
	Source/LSTrackIO.m \
	Source/LSMapLinks.m \
	Source/LSBackup.m \
	Source/LSScheduler.m \
	Source/LSScheduleViewController.m \
	Source/BookmarksManager.m \
	Source/OverlayWindow.m \
	Source/LSMiniPlayer.m \
	Source/LSGlassSheet.m \
	Source/LSFadingScroll.m \
	Source/LSOverlayRoot.m \
	Source/MapPickerViewController.m \
	Source/MapPickerViewController+Route.m \
	Source/MapPickerViewController+Draw.m \
	Source/MapPickerViewController+Undo.m \
	Source/MapPickerViewController+Sheet.m \
	Source/MapPickerViewController+Record.m \
	Source/MapPickerViewController+Roads.m \
	Source/MapPickerViewController+Places.m \
	Source/MapPickerViewController+Bookmarks.m \
	Source/PersistenceManager.m

LocationSpoofer_CFLAGS = -fobjc-arc -Wall -Wextra -ISource
LocationSpoofer_FRAMEWORKS = Foundation UIKit CoreLocation MapKit UniformTypeIdentifiers
LocationSpoofer_LDFLAGS = -install_name @executable_path/Frameworks/LocationSpoofer.dylib

include $(THEOS)/makefiles/library.mk
