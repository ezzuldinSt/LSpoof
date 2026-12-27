#import "LSFadingScroll.h"
#import "MapPickerViewController.h"
#import "SessionController.h"
#import "BookmarksManager.h"
#import "LSUI.h"
#import "LSRoute.h"
#import "LSRouteStore.h"
#import "LSPlaceVisit.h"
#import "LSSpeedView.h"
#import <MapKit/MapKit.h>
NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LSPickerTab) { LSPickerTabLocation, LSPickerTabRoute, LSPickerTabSaved };
// Matches the order of the "Map taps" segments.
typedef NS_ENUM(NSInteger, LSEndpoint) { LSEndpointFrom, LSEndpointStop, LSEndpointTo };
typedef NS_ENUM(NSInteger, LSRouteTone) { LSRouteToneInfo, LSRouteToneBusy, LSRouteToneSuccess, LSRouteToneError };
@interface LSStartAnnotation : MKPointAnnotation @end
@interface LSDestinationAnnotation : MKPointAnnotation @end
@interface LSStopAnnotation : MKPointAnnotation @end
@interface LSMovingAnnotation : MKPointAnnotation @end
@interface LSRealAnnotation : MKPointAnnotation @end
// A place's name, or its coordinates while it has none.
FOUNDATION_EXPORT NSString *LSPlaceText(id<MKAnnotation> place);
// An icon with a 44 pt target and no background of its own, for a glass panel over the map.
FOUNDATION_EXPORT UIButton *LSPlainIconButton(NSString *symbol, NSString *label, UIColor *tint, UIColor * _Nullable fill);

// The Saved list. In the panel over the map a drag down at its top moves the panel.
@interface LSSheetTable : LSFadingTableView
@property (nonatomic) BOOL inPanel;
@end
@interface MapPickerViewController () <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic) LSPickerTab tab;
@property (nonatomic) LSEndpoint endpoint;
@property (nonatomic) BOOL closed;
@property (nonatomic) NSUInteger selectionRevision;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UISegmentedControl *tabs;
@property (nonatomic, strong) LSStatusChip *statusChip;
@property (nonatomic, strong) UILabel *brandLabel;
@property (nonatomic, strong) UILabel *appliedLabel;
@property (nonatomic, strong) UIView *mapContainer;
@property (nonatomic, strong) NSLayoutConstraint *mapHeight;
@property (nonatomic, strong) UIButton *mapStyleButton;
@property (nonatomic, strong) UIButton *coordinateCopyButton;
@property (nonatomic, strong) UIButton *useRealButton;
@property (nonatomic, strong) UIStackView *locationActions;
@property (nonatomic, strong) MKMapView *mapView;
@property (nonatomic, strong) UIButton *mapRetryButton;
@property (nonatomic, strong) UIButton *realCenterButton;
@property (nonatomic, strong) UILabel *mapHintLabel;
@property (nonatomic, strong) UILabel *mapErrorLabel;
@property (nonatomic) BOOL mapFailed;
@property (nonatomic, strong) UILabel *realNoticeLabel;
@property (nonatomic, strong) UIView *locationIntro;
@property (nonatomic, strong) UIView *locationDetails;
@property (nonatomic, strong) UILabel *placeLabel;
@property (nonatomic, strong) UILabel *coordinateLabel;
@property (nonatomic, strong) UIButton *savePlaceButton;
@property (nonatomic, strong) UIButton *scheduleButton;
@property (nonatomic, strong) UIView *scheduleBanner;
@property (nonatomic, strong) UILabel *scheduleLabel;
@property (nonatomic) CLLocationCoordinate2D selectedCoordinate;
@property (nonatomic) BOOL hasSelection;
@property (nonatomic, copy) NSString *selectedName;
@property (nonatomic, strong, nullable) MKPointAnnotation *pin;
@property (nonatomic, strong, nullable) MKCircle *radiusCircle;
@property (nonatomic, strong, nullable) LSMovingAnnotation *appliedPin;
@property (nonatomic, strong, nullable) LSRealAnnotation *realPin;
@property (nonatomic, strong, nullable) CLLocationManager *realManager;
@property (nonatomic) NSUInteger realRevision;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *holdButton;
@property (nonatomic, strong) UIButton *offButton;
@property (nonatomic, strong) UIStackView *playbackRow;
@property (nonatomic) LSSessionMode previousMode;
@property (nonatomic) NSTimeInterval lastUIUpdate;

@property (nonatomic, strong) UIView *routeEndpointsPanel;
@property (nonatomic, strong) UIView *routeDetailsPanel;
@property (nonatomic, strong) UIButton *fromButton;
@property (nonatomic, strong) UIButton *toButton;
@property (nonatomic, strong) UISegmentedControl *endpointSegment;
@property (nonatomic, strong) UISegmentedControl *profileSegment;
@property (nonatomic, strong) LSSpeedView *speedView;
// While the speed is typed: the top of the keyboard on the screen, and how much of the planner's
// scroll view is under it.
@property (nonatomic) CGRect keyboardFrame;
@property (nonatomic) CGFloat keyboardCover;
// When the trip time may follow the slider again; working it out takes a while on a long route.
@property (nonatomic) NSTimeInterval speedPreviewAt;
@property (nonatomic, strong) UIButton *drawPathButton;
// The drift pattern the next run of the draft plays with, so its trip time is the one shown.
@property (nonatomic) NSUInteger draftVariationSeed;
@property (nonatomic, strong) UILabel *progressPercentLabel;
@property (nonatomic, strong) UIView *progressPanel;
@property (nonatomic, strong) UIButton *buildRouteButton;
@property (nonatomic, strong) UIButton *swapButton;
@property (nonatomic, strong) UILabel *routeFeedback;
@property (nonatomic, strong) UILabel *routeSummary;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UIActivityIndicatorView *routeSpinner;
@property (nonatomic, strong, nullable) LSStartAnnotation *startPin;
@property (nonatomic, strong, nullable) LSDestinationAnnotation *endPin;
// Planned stops between From and To, in order (up to 10).
@property (nonatomic, strong) NSMutableArray<LSStopAnnotation *> *routeStops;
@property (nonatomic, strong) UIStackView *stopsStack;
@property (nonatomic, strong) UIButton *addStopButton;
@property (nonatomic, strong, nullable) LSRoute *fetchedRoute;
@property (nonatomic, strong, nullable) MKPolyline *routePolyline;
@property (nonatomic, strong, nullable) MKDirections *directions;
@property (nonatomic, strong, nullable) MKLocalSearch *linkSearch;
@property (nonatomic) NSUInteger routeRevision;
@property (nonatomic) double draftSpeedKmh;
@property (nonatomic) BOOL draftRecordedPace;
@property (nonatomic) double draftPaceMultiplier;
@property (nonatomic) BOOL routeDraftChanged;
// The planner is folded over the route that plays or has just arrived: the map only shows it, until
// Edit route opens the planner again.
@property (nonatomic) BOOL routeFolded;
@property (nonatomic, strong) UIButton *recordedChip;
@property (nonatomic, strong) UIButton *motionButton;
@property (nonatomic, strong) UIButton *waitButton;
@property (nonatomic, strong) UIButton *finishButton;
@property (nonatomic, strong) UIButton *shareButton;
@property (nonatomic, strong) UIButton *importButton;
@property (nonatomic, strong) UIStackView *liveSpeedRow;
@property (nonatomic, strong) UILabel *liveSpeedLabel;
@property (nonatomic, strong) UIButton *slowerButton;
@property (nonatomic, strong) UIButton *fasterButton;

@property (nonatomic, strong) LSSheetTable *savedTable;
@property (nonatomic) BOOL savedReordering; // The table's own editing is also on while a row is swiped open.
@property (nonatomic, strong) UIView *savedToolbar;
@property (nonatomic, strong) UIButton *editSavedButton;
@property (nonatomic, strong) UILabel *savedHint;
@property (nonatomic, strong) NSArray<LSBookmark *> *savedPlaces;
@property (nonatomic, strong) NSArray<NSDictionary *> *recents;

- (void)updateWorkspace;
- (void)updateFooter;
- (void)refreshSession;
// After folding or unfolding the planner: the hint on the map and what can be dragged there.
- (void)routeFoldChanged;
- (void)setSelection:(CLLocationCoordinate2D)coordinate name:(NSString *)name;
- (void)renderSelectedLocation;
- (void)openPlaceChooser:(NSString *)title coordinate:(CLLocationCoordinate2D)coordinate completion:(void (^)(CLLocationCoordinate2D, NSString *))completion;
- (void)makeRoomForKeyboard; // For the speed field, while it is typed in.
- (void)showMessage:(NSString *)message;
- (void)showMessage:(NSString *)message symbol:(nullable NSString *)symbol;
- (void)updateRadiusPreview;
- (void)updateRealLocation;
- (void)confirmAction:(NSString *)title message:(NSString *)message button:(NSString *)button action:(dispatch_block_t)action;
- (void)confirmAction:(NSString *)title message:(NSString *)message button:(NSString *)button destructive:(BOOL)destructive action:(dispatch_block_t)action;
- (void)applyCoordinate:(CLLocationCoordinate2D)coordinate name:(NSString *)name;
- (void)dismissPicker;
- (void)presentEditor:(UIViewController *)editor;
- (void)presentShareItems:(NSArray *)items from:(UIView *)source;
- (void)updateScheduleBanner;
- (void)openSchedule;
@end

@interface MapPickerViewController (LSRouteUI)
- (void)buildRouteUI;
- (void)restoreRoute;
- (void)updateRouteUI;
- (void)aimAtMissingEndpoint;
- (void)assignEndpoint:(LSEndpoint)endpoint coordinate:(CLLocationCoordinate2D)coordinate name:(NSString *)name;
- (void)cancelDirections;
- (void)invalidateRouteDraft;
- (void)fetchRoute;
- (MKDirections *)directionsForRequest:(MKDirectionsRequest *)request;
- (void)startDraftRoute;
- (void)chooseEndpoint:(UIButton *)sender;
- (void)updatePlayback;
- (void)importMapLinkText:(NSString *)text;
- (void)endpointChanged;
- (void)updateEndpointHint;
- (void)moveStop:(LSStopAnnotation *)stop to:(CLLocationCoordinate2D)coordinate name:(NSString *)name;
- (UIMenu *)importMenu;
- (void)openTrackFile;
- (void)importTrackAtURL:(NSURL *)url;
- (nullable LSPlaybackOptions *)draftOptions;
// The planner's own copy of a route it had when a question was asked: a lookup may have added what
// is known about its roads since. The route itself when the planner has another one now.
- (LSRoute *)currentVersionOfRoute:(LSRoute *)route;
// A playback setting changed: the playing draft takes it, with a message, and the panel shows it.
- (void)optionsChanged:(nullable NSString *)message;
- (void)mapZoomChanged; // The arrows on the route line keep their size.
// Saved routes and resume (#20).
- (void)saveCurrentRoute;
// Fills the planner with a saved route as a draft; start also starts it (asking first when
// that replaces what is applied).
- (void)loadSavedRoute:(LSRouteArchive *)route start:(BOOL)start;
- (void)resumeStoppedRoute;
// A route from before Turn off comes back: playing on, or held where it was stopped.
- (void)resumeRouteOffer:(LSResumeOffer *)offer;
- (void)keepRouteOffer:(LSResumeOffer *)offer;
- (void)routeStoppedPartWay;
- (void)updateResumeButton;
// The name prompt Save route and Rename share; save gets a valid name and says if it was kept.
- (void)promptRouteName:(NSString *)name title:(NSString *)title button:(NSString *)button save:(BOOL (^)(NSString *name))save;
- (void)nameNewRoute:(LSRoute *)route;
// The points drawn between two places of the draft (#34). The leg between them becomes a direct
// one; the route is built again by rebuildAfterDrawing.
// NO when that changes nothing.
- (BOOL)storeDrawnPoints:(NSData *)points from:(MKPointAnnotation *)from to:(MKPointAnnotation *)to;
- (void)rebuildAfterDrawing;
- (void)setRouteLineDimmed:(BOOL)dimmed;
@end

// Drawing a leg on the map, tap by tap, for paths no street follows: inside a building, across a
// field (#34; MapPickerViewController+Draw.m). The points belong to the leg, they are not stops.
@interface MapPickerViewController (LSRouteDraw)
@property (nonatomic, readonly) BOOL isDrawingPath;
- (void)beginDrawingFrom:(MKPointAnnotation *)from to:(MKPointAnnotation *)to points:(nullable NSData *)points title:(NSString *)title;
- (void)addDrawnPoint:(CLLocationCoordinate2D)coordinate;
// Ends drawing and keeps the points, without building the route. NO when nothing changed.
- (BOOL)keepDrawing;
// Ends drawing, keeps the points and builds the route.
- (void)finishDrawing;
// Puts the line being drawn on a new map view.
- (void)refreshDrawing;
- (void)undoDrawnPoint;
- (nullable MKOverlayRenderer *)drawRendererForOverlay:(id<MKOverlay>)overlay;
@end

// What Undo puts back besides the places, their legs and the path: not the speed, which may have been
// changed since on the floating button, unless the edit itself changed it.
typedef NS_ENUM(NSInteger, LSRouteEditScope) { LSRouteEditPlaces, LSRouteEditSpeed, LSRouteEditWaits, LSRouteEditEverything };
// Undo for every edit of the planner (MapPickerViewController+Undo.m).
@interface MapPickerViewController (LSRouteUndo)
// Call before changing the draft, with what is about to happen in the past tense: "moved From".
- (void)willEditRoute:(NSString *)what;
- (void)willEditRoute:(NSString *)what scope:(LSRouteEditScope)scope;
- (void)undoRouteEdit;
- (BOOL)canUndoRouteEdit;
- (void)updateUndoButton;
// A message that offers to take back the latest edit.
- (void)offerUndo:(NSString *)message symbol:(NSString *)symbol;
// The same with another button, for as long as it is the latest.
- (void)offer:(NSString *)title message:(NSString *)message symbol:(NSString *)symbol action:(dispatch_block_t)action;
// Undo; quietly, without a message, before another edit takes its place.
- (void)takeBackRouteEditQuietly:(BOOL)quietly;
@end
@class LSRouteEdit;
@interface MapPickerViewController () // Undo
@property (nonatomic, strong, nullable) NSMutableArray<LSRouteEdit *> *routeEdits;
@property (nonatomic, weak, nullable) LSRouteEdit *undoToastEdit;
@property (nonatomic, strong, nullable) UIView *undoPanel;
@property (nonatomic, strong, nullable) UIButton *undoButton;
@property (nonatomic) BOOL undoShown;
// The pin being dragged and where it came from.
@property (nonatomic, strong, nullable) MKPointAnnotation *routeDragPin;
@property (nonatomic) CLLocationCoordinate2D routeDragFrom;
// The path in effect. While the segments report a tap they already show the new one.
@property (nonatomic) NSInteger routePathIndex;
// A drawing was kept that the built route does not have yet.
@property (nonatomic) BOOL routeLineStale;
@end

// Recording where the phone really goes (#34; MapPickerViewController+Record.m).
@interface MapPickerViewController (LSRecordUI)
- (UIView *)buildRecordCard;
- (void)updateRecordCard;
- (void)recordTapped;
// After Stop: a name, then Saved routes and, if wanted, a GPX, TCX or FIT file.
- (void)finishRecording;
@end
// Writes LSTrackPoint values as a "GPX", "TCX" or "FIT" file in the temporary folder. Not on the
// main thread for long tracks. nil when it could not be written.
FOUNDATION_EXPORT NSURL * _Nullable LSWriteTrackFile(NSData *trackPoints, NSString *name, NSString * _Nullable activity, NSString *format);

@interface MapPickerViewController (LSBookmarksUI)
- (void)buildSavedUI;
- (void)reloadSavedPlaces;
- (void)layoutSavedHeader;
- (void)saveSelectedPlace;
- (NSInteger)savedRowsInSection:(NSInteger)section;
- (UITableViewCell *)savedCell:(NSIndexPath *)path;
- (void)previewSavedPlace:(NSIndexPath *)path;
- (nullable UIContextMenuConfiguration *)savedMenu:(NSIndexPath *)path;
- (void)moveSavedPlace:(NSIndexPath *)source to:(NSIndexPath *)destination;
- (nullable UISwipeActionsConfiguration *)savedSwipeActions:(NSIndexPath *)path leading:(BOOL)leading;
// Wander radius choices for a saved place, as a submenu.
- (UIMenu *)radiusMenuForBookmark:(LSBookmark *)place;
@end
// Per-area additions. Each screen owner adds its own properties and declarations in its
// own block so concurrent work on the picker does not collide.
@interface MapPickerViewController () // Shell, header, Location tab and footer (MapPickerViewController.m)
// The map runs edge to edge under a floating glass header, place card, control cluster and
// footer. This guide (owned by mapContainer, kept across map retries) is the part of the map
// nothing covers; pin map overlays inside it.
@property (nonatomic, strong) UILayoutGuide *mapVisibleGuide;
// How far the floating surfaces reach into mapView's bounds on each edge.
- (UIEdgeInsets)mapObscuredInsets;
// Fit a rect or a spot into the uncovered part of the map (setVisibleMapRect and setRegion fit
// the whole view, part of which is under the header). Respects Reduce Motion.
- (void)focusMapOnRect:(MKMapRect)rect animated:(BOOL)animated;
- (void)focusMapOnCoordinate:(CLLocationCoordinate2D)coordinate meters:(double)meters animated:(BOOL)animated;
// Switch workspace the way tapping the tab does: drops pending choosers and route lookups,
// keeps the segmented control in sync, rebuilds the workspace and moves VoiceOver focus to it.
// Call it instead of setting `tab` directly; set the selection after it returns.
- (void)showTab:(LSPickerTab)tab animated:(BOOL)animated;
// Shows or hides the hint pill over the map for the tab and what taps do there.
- (void)updateMapHint;
// The floating footer glass, for LSShowToastAbove / LSShowActionToast so a toast sits just
// above it; nil while the footer is hidden (the toast then sits above the safe area).
- (nullable UIView *)toastAnchorView;
@end
@class LSRouteRailView, LSRouteInstrumentView, LSRouteStatView, LSRouteArrows, LSRouteArrowRenderer;
@interface MapPickerViewController () // Route planner and playback (MapPickerViewController+Route.m)
// Planner card: From, stops and To on one connected rail, and endpointSegment for what a map
// tap sets.
@property (nonatomic, strong) LSRouteRailView *routeFromRail;
@property (nonatomic, strong) LSRouteRailView *routeToRail;
@property (nonatomic, strong) LSRouteRailView *routeAddRail;
@property (nonatomic) BOOL routeHighlightQueued;
// Legs (From to stop 1, …, the last stop to To): the row under each place that sets how the
// next leg is travelled, and the directions already looked up per leg (both ends and the path
// type), so changing one leg's path or one stop only looks up the legs that changed.
@property (nonatomic, strong) UIView *routeFromRow;
@property (nonatomic, strong) UIStackView *routeFirstLegStack;
@property (nonatomic, copy, nullable) NSArray<UIButton *> *routeLegButtons;
@property (nonatomic, copy, nullable) NSArray<LSRouteRailView *> *routeLegRails;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSString *, LSRouteLegPath *> *routeLegCache;
// The leg whose lookup failed last, for the recovery button; -1 when none did.
@property (nonatomic) NSInteger routeFailedLeg;
// Status card: hint, busy, error and ready states.
@property (nonatomic, strong) UIView *routeFeedbackWrap;
@property (nonatomic, strong) UIImageView *routeFeedbackIcon;
@property (nonatomic) NSInteger routeFeedbackTone;
@property (nonatomic) BOOL routeFeedbackIsHint;
@property (nonatomic) BOOL routeSuggestsOtherPath;
@property (nonatomic, strong) UIButton *routeRecoveryButton;
@property (nonatomic, strong) UIView *routeStatsWrap;
@property (nonatomic, copy) NSArray<LSRouteStatView *> *routeStats;
@property (nonatomic, strong) UIView *routeToolsWrap;
@property (nonatomic) NSUInteger routeExportRevision;
// Link and file imports: a token per import, so a superseded one can clear its busy status.
@property (nonatomic) NSUInteger routeImportToken;
@property (nonatomic) BOOL routeImportActive;
// While the drafted route plays, the planner folds into a one-line trip summary.
@property (nonatomic, strong) UIView *routeEndpointsCard;
@property (nonatomic, strong) UIView *routeTripCard;
@property (nonatomic, strong) UILabel *routeTripLabel;
@property (nonatomic, strong) UIView *routeTripRow;
@property (nonatomic, copy, nullable) NSString *routeTripKey;
@property (nonatomic, copy, nullable) NSString *routeTripNext;
@property (nonatomic, strong) UIView *routeEditHeader;
@property (nonatomic) BOOL routeEditorOpen;
// Map: an outline under the route, the travelled part dimmed, and the draw-in once built.
@property (nonatomic, strong, nullable) MKPolyline *routeCasing;
@property (nonatomic, weak, nullable) MKPolylineRenderer *routeLineRenderer;
@property (nonatomic, weak, nullable) MKPolylineRenderer *routeCasingRenderer;
@property (nonatomic, strong, nullable) MKPolyline *routeTrail; // The grey under the travelled part.
@property (nonatomic, weak, nullable) MKPolylineRenderer *routeTrailRenderer;
// Small arrows on the line, the way the route goes.
@property (nonatomic, strong, nullable) LSRouteArrows *routeArrows;
@property (nonatomic, weak, nullable) LSRouteArrowRenderer *routeArrowRenderer;
@property (nonatomic) double routeTraveledShown;
@property (nonatomic) NSTimeInterval routeTraveledAt;
@property (nonatomic) NSUInteger routeDrawRevision;
@property (nonatomic) BOOL routeDrawInPending;
@property (nonatomic, weak, nullable) UIView *routeTraceView;
@property (nonatomic, copy, nullable) NSArray<MKAnnotationView *> *routeHiddenMarkers;
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *routeHiddenMarkerAlphas;
@property (nonatomic, copy, nullable) NSArray<UIGestureRecognizer *> *routeDrawGestures;
// Playback instrument and the spoken milestones (halfway, each stop, arrival).
@property (nonatomic, strong) LSRouteInstrumentView *routeInstrument;
@property (nonatomic, weak, nullable) LSRoute *milestoneRoute;
@property (nonatomic) double milestoneCovered;
@property (nonatomic) NSUInteger milestoneStops;
@property (nonatomic) BOOL milestoneHalfway;
@property (nonatomic) BOOL milestoneArrived;
@end
@interface MapPickerViewController () // Drawing a leg (#34; MapPickerViewController+Draw.m)
@property (nonatomic, strong, nullable) NSMutableData *drawPoints;   // nil unless drawing.
@property (nonatomic, strong, nullable) MKPointAnnotation *drawFrom;
@property (nonatomic, strong, nullable) MKPointAnnotation *drawTo;
@property (nonatomic, strong, nullable) id<MKOverlay> drawOverlay;
@property (nonatomic, strong, nullable) UIView *drawBar;
@property (nonatomic, strong, nullable) UILabel *drawLabel;
@property (nonatomic, strong, nullable) UIButton *drawUndoButton;
@end
// How a drive treats the road it is on (#34; MapPickerViewController+Roads.m).
@interface MapPickerViewController (LSRoadsUI)
- (UIView *)buildRoadsRow;
- (void)updateRoadsRow;
// Asks for what the draft's switches need and its route lacks.
- (void)refreshRoads;
- (void)roadsChanged:(NSNotification *)note;
// Asks whether OpenStreetMap's servers may be used, with what is sent there, unless that is settled.
- (void)askForRoadLookup:(dispatch_block_t)allowed;
// Takes back every yes to OpenStreetMap's servers.
- (void)forbidRoadLookup;
- (UIAction *)mapErrorItem; // Goes wherever OpenStreetMap's data is shown.
// The draft has a part on the driving path, whose roads can be known.
- (BOOL)draftDrives;
// A leg at this speed on this path is driven at the limits.
- (BOOL)followsLimitsOnPath:(MKDirectionsTransportType)path speed:(double)kmh;
- (double)limitFactor;
// "the speed limits", "10 % over the limits".
- (NSString *)limitsPhrase;
// "stops at lights", "in current traffic" and so on, for the route summary.
- (NSArray<NSString *> *)roadSummaryOfRoute:(LSRoute *)route options:(LSPlaybackOptions *)options;
@end

@interface MapPickerViewController () // Roads
@property (nonatomic, strong) UIButton *roadsButton;
// How far over or under the limits this route goes, when Slower, Faster or a saved route set it
// for this one only; 0 for the setting in the menu.
@property (nonatomic) double draftLimitFactor;
@property (nonatomic, strong) UILabel *roadsLabel;
@property (nonatomic, strong) UIView *roadsWrap;
@end
// Garages, drive-thrus and gates: what kind of place a stop or To is (#34;
// MapPickerViewController+Places.m).
@interface MapPickerViewController (LSPlacesUI)
- (void)buildVisitButtons;
- (void)updateVisitButtons;
// The submenu "Type of place" for a stop's menu, built when it opens.
- (UIMenu *)visitMenuForPlace:(MKPointAnnotation *)place;
// "garage, floor 5"; nil for an ordinary place.
- (nullable NSString *)visitCaptionOfPlace:(MKPointAnnotation *)place;
// What the route does at such places, for its summary.
- (NSArray<NSString *> *)visitSummaryOfRoute:(LSRoute *)route;
// Asks for the building's shape when the place needs it and the user allowed it.
- (void)lookUpVisitOfPlace:(nullable MKPointAnnotation *)place;
@end
@interface MapPickerViewController (LSPlacesStorage) // In MapPickerViewController+Route.m, where the places keep their settings.
- (nullable LSPlaceVisit *)visitOfPlace:(nullable MKPointAnnotation *)place;
- (void)storeVisit:(nullable LSPlaceVisit *)visit ofPlace:(MKPointAnnotation *)place;
- (double)waitOfPlace:(nullable MKPointAnnotation *)place;
- (void)rebuildAfterVisitChange;
- (BOOL)isPlayingDraft;
// A copy of what a place carries besides its pin: how the leg from it is travelled and what was drawn
// for it, its wait, and what kind of place it is.
- (id)settingsOfPlace:(MKPointAnnotation *)place;
- (void)setSettings:(id)settings ofPlace:(MKPointAnnotation *)place;
@end
// Parts of the planner that Undo puts back (MapPickerViewController+Route.m).
@interface MapPickerViewController (LSRouteParts)
- (void)routeFollowsMode:(LSSessionMode)mode from:(LSSessionMode)previous;
- (void)savedRouteLearned:(LSRoute *)route;
- (void)setRouteFeedback:(nullable NSString *)text tone:(LSRouteTone)tone;
- (void)adoptSettingsOfOptions:(LSPlaybackOptions *)options roads:(BOOL)roads;
- (NSString *)driveOnRoads;
- (void)openRouteEditor;
- (void)applyLegSpeedsToDraft;
- (void)applyWaitsToDraft;
- (void)showDraftRoute:(LSRoute *)route;
- (void)renumberStops;
- (void)rebuildStopRows;
@end
@interface MapPickerViewController () // Type of place
@property (nonatomic, strong) UIButton *fromVisitButton;
@property (nonatomic, strong) UIButton *toVisitButton;
// The place whose building is being looked up.
@property (nonatomic, weak, nullable) MKPointAnnotation *visitLookup;
@end
@interface MapPickerViewController () // Recorder (#34; MapPickerViewController+Record.m)
@property (nonatomic, strong) UIButton *recordButton;
@property (nonatomic, strong) UIView *recordCard;
@property (nonatomic, strong) LSStatusChip *recordChip;
@property (nonatomic, strong) UILabel *recordTime;
@property (nonatomic, strong) UILabel *recordDetail;
@property (nonatomic, strong) UILabel *recordNote;
@property (nonatomic, strong) UIButton *recordPrimary;
@property (nonatomic, strong) UIButton *recordSecondary;
@end
@interface MapPickerViewController (LSRouteMapStyle)
// Called by the map delegate in MapPickerViewController.m. Return nil to use the default renderer.
- (nullable MKOverlayRenderer *)routeRendererForOverlay:(id<MKOverlay>)overlay;
// Called after the default styling of a From, stop or To marker.
- (void)styleRouteAnnotationView:(MKMarkerAnnotationView *)view;
@end
@interface MapPickerViewController () // Saved routes and resume (#20; MapPickerViewController+Route.m, +Bookmarks.m)
@property (nonatomic, strong) UIButton *saveRouteButton;
@property (nonatomic, strong) UIButton *resumeRouteButton;
@property (nonatomic, copy, nullable) NSString *resumeButtonKey;
// The drafted route that came from, or was saved as, this saved route.
@property (nonatomic, weak, nullable) LSRoute *savedRouteSource;
@property (nonatomic, copy, nullable) NSString *savedRouteSourceID;
// Saved tab: the routes the filter lets through, and how many there are in all.
@property (nonatomic, copy, nullable) NSArray<LSRouteArchive *> *savedRoutes;
@property (nonatomic) NSUInteger allSavedRouteCount;
@end
@interface MapPickerViewController () // Saved places (MapPickerViewController+Bookmarks.m)
// Every saved place; savedPlaces and recents hold only the rows the filter lets through.
@property (nonatomic, strong, nullable) NSArray<LSBookmark *> *allSavedPlaces;
@property (nonatomic) NSUInteger allRecentCount;
// Identity of each visible row per section, so changes animate instead of reloading.
@property (nonatomic, copy, nullable) NSArray<NSArray<NSString *> *> *savedRowKeys;
@property (nonatomic, strong, nullable) NSArray<UITableViewHeaderFooterView *> *savedSectionHeaders;
@property (nonatomic, strong, nullable) UIButton *savedClearButton;
@property (nonatomic, strong, nullable) UISearchTextField *savedFilterField;
@property (nonatomic, strong, nullable) UIView *savedEmptyHolder;
@property (nonatomic, copy, nullable) NSString *savedEmptyVariant;
@property (nonatomic, strong, nullable) UIView *savedTip;
@property (nonatomic, strong, nullable) UIView *savedToastAnchor;
@property (nonatomic, copy, nullable) NSString *savedPulseKey;
// Bumped on every filter edit, so only the last one, once typing pauses, is announced.
@property (nonatomic) NSUInteger savedFilterRevision;
// What the session holds: the Applied badge and the distances shown on rows.
@property (nonatomic) NSInteger savedSessionMode;
@property (nonatomic) CLLocationCoordinate2D savedHeldCoordinate;
@property (nonatomic) CLLocationCoordinate2D savedReferenceCoordinate;
@end
// One panel over the map, phone upright (MapPickerViewController+Sheet.m).
typedef NS_ENUM(NSInteger, LSSheetHeight) { LSSheetLow, LSSheetHalf, LSSheetFull };
@interface MapPickerViewController () // One panel
@property (nonatomic, strong, nullable) UIView *sheet;
@property (nonatomic, strong) UIScrollView *sheetScroll;
@property (nonatomic, strong) UIStackView *sheetStack;
@property (nonatomic, strong) UIView *sheetGrabber;
@property (nonatomic, strong) NSLayoutConstraint *sheetTop;
@property (nonatomic, weak, nullable) UIPanGestureRecognizer *sheetFooterDrag;
@property (nonatomic) LSSheetHeight sheetHeight;
@property (nonatomic) LSSheetHeight sheetRest;      // Low or half, the last one: the map keeps clear of it.
@property (nonatomic) LSSheetHeight sheetBeforeDrawing;
@property (nonatomic) BOOL visitWaitsForDrawing; // A building's shape arrived while a line was being drawn.
@property (nonatomic) BOOL sheetDragging;
@property (nonatomic, strong) UIView *sheetBody;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *sheetHeights; // By tab: the height it was left at.
@property (nonatomic, strong) UIStackView *placeInfo;   // The place's state, name and coordinates.
@property (nonatomic, strong) UIScrollView *placeScroll;
@property (nonatomic, strong) UIView *sideBody;            // The side panel's inside: the planner or the Saved list.
@property (nonatomic, strong) UIStackView *placeStack;
@property (nonatomic, copy) NSArray<UIButton *> *routeStatusButtons; // Resume, Build and the other way to go.
@property (nonatomic) CGFloat sheetDragFrom, sheetDragTop;
@property (nonatomic) NSUInteger sheetMapRevision;
@property (nonatomic) BOOL routeFitted;             // The map shows the whole route, until it is moved.
@property (nonatomic) NSTimeInterval routeFittedAt;
@property (nonatomic, strong) UIStackView *playRow;
@property (nonatomic, strong) UIButton *sheetSlower, *sheetPlay, *sheetFaster, *sheetOff;
@property (nonatomic, strong) UIButton *sheetHold;
@property (nonatomic, strong) UIStackView *routeCardsStack, *routeDetailsStack, *routeStatusStack;
@property (nonatomic, strong) UIView *routeStatusCard;
// The shell's own views that the panel needs.
@property (nonatomic, strong) UIView *chromeView;
@property (nonatomic, strong) UIView *footerView;
@property (nonatomic, strong) UIStackView *panelsStack, *sideStack, *footerPrimaryRow;
@property (nonatomic, strong) NSLayoutConstraint *mapGuideToBottom;
@property (nonatomic) BOOL didInitialMapFit;
// Landscape on a phone: the header, the place card, the planner and Saved share a side panel on
// the leading edge, the map fills the rest and the footer floats at its bottom.
@property (nonatomic) BOOL sideLayout;
@end
@interface MapPickerViewController (LSSheet)
@property (nonatomic, readonly) BOOL sheetShown, sheetPlays;
- (void)buildSheet;
- (void)arrangePanelsForSide:(BOOL)side;
- (void)leaveSheetOfTab:(LSPickerTab)tab;
- (void)enterSheetOfTab:(LSPickerTab)tab;
- (void)placeSheet;
- (void)trimRouteStatus;
- (void)keepMapClearOfSheet:(CLLocationCoordinate2D)middle;
- (void)sheetContentChanged;
- (void)updatePlayRow;
- (void)placeScheduleButton;
- (void)setSheetHeight:(LSSheetHeight)height animated:(BOOL)animated;
@end
@interface MapPickerViewController (LSSheetNeeds)
- (CGPoint)middleOfFreeMap;
- (void)centerMapOn:(CLLocationCoordinate2D)coordinate animated:(BOOL)animated;
- (void)turnOff;
- (void)holdHere;
- (void)slowerTapped;
- (void)fasterTapped;
- (void)instrumentPlayPause;
@end
NS_ASSUME_NONNULL_END
