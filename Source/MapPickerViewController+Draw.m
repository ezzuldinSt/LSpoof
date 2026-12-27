#import "MapPickerViewController+Private.h"

// Plenty for a building or a field; a longer path is better imported as a GPX file.
static const NSUInteger kLSMaximumDrawnPoints = 500;

#pragma mark - Line

// The line being drawn, with room around it so the points at its edges are not cut off.
@interface LSDrawOverlay : NSObject <MKOverlay>
@property (nonatomic, readonly) CLLocationCoordinate2D coordinate;
@property (nonatomic, readonly) MKMapRect boundingMapRect;
@property (nonatomic, readonly) NSData *mapPoints;
@end
@implementation LSDrawOverlay
- (instancetype)initWithCoordinates:(const CLLocationCoordinate2D *)coordinates count:(NSUInteger)count {
    self = [super init];
    if (!self) return nil;
    NSMutableData *points = [NSMutableData dataWithLength:sizeof(MKMapPoint) * count];
    MKMapPoint *values = points.mutableBytes;
    MKMapRect rect = MKMapRectNull;
    for (NSUInteger index = 0; index < count; index++) {
        values[index] = MKMapPointForCoordinate(coordinates[index]);
        rect = MKMapRectUnion(rect, MKMapRectMake(values[index].x, values[index].y, 0, 0));
    }
    double pad = MAX(MKMapRectGetWidth(rect), MKMapRectGetHeight(rect)) * 0.3 + 60 * MKMapPointsPerMeterAtLatitude(coordinates[0].latitude);
    _mapPoints = points;
    _boundingMapRect = MKMapRectInset(rect, -pad, -pad);
    _coordinate = MKCoordinateForMapPoint(MKMapPointMake(MKMapRectGetMidX(rect), MKMapRectGetMidY(rect)));
    return self;
}
@end

// Solid as far as it is drawn, dashed for the straight rest to the end, with a dot per point.
@interface LSDrawRenderer : MKOverlayRenderer
@end
@implementation LSDrawRenderer {
    UIColor *_line, *_casing;
}
- (instancetype)initWithOverlay:(id<MKOverlay>)overlay traits:(UITraitCollection *)traits {
    self = [super initWithOverlay:overlay];
    // Drawing runs off the main thread, where dynamic colours would not know the appearance.
    _line = [LSRouteColor() resolvedColorWithTraitCollection:traits];
    _casing = traits.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.02 green:0.08 blue:0.08 alpha:0.9] : UIColor.whiteColor;
    return self;
}
- (void)drawMapRect:(MKMapRect)mapRect zoomScale:(MKZoomScale)zoomScale inContext:(CGContextRef)context {
    (void)mapRect;
    LSDrawOverlay *overlay = (LSDrawOverlay *)self.overlay;
    NSUInteger count = overlay.mapPoints.length / sizeof(MKMapPoint);
    if (count < 2 || !(zoomScale > 0)) return;
    const MKMapPoint *points = overlay.mapPoints.bytes;
    CGFloat unit = 1 / zoomScale;
    CGMutablePathRef drawn = CGPathCreateMutable(), rest = CGPathCreateMutable();
    for (NSUInteger index = 0; index + 1 < count; index++) {
        CGPoint point = [self pointForMapPoint:points[index]];
        if (index == 0) CGPathMoveToPoint(drawn, NULL, point.x, point.y);
        else CGPathAddLineToPoint(drawn, NULL, point.x, point.y);
    }
    CGPoint last = [self pointForMapPoint:points[count - 2]], end = [self pointForMapPoint:points[count - 1]];
    CGPathMoveToPoint(rest, NULL, last.x, last.y);
    CGPathAddLineToPoint(rest, NULL, end.x, end.y);
    CGContextSetLineCap(context, kCGLineCapRound);
    CGContextSetLineJoin(context, kCGLineJoinRound);
    CGContextSetStrokeColorWithColor(context, _casing.CGColor);
    CGContextSetLineWidth(context, 8 * unit);
    CGContextAddPath(context, drawn);
    CGContextAddPath(context, rest);
    CGContextStrokePath(context);
    CGContextSetStrokeColorWithColor(context, _line.CGColor);
    CGContextSetLineWidth(context, 4.5 * unit);
    CGContextAddPath(context, drawn);
    CGContextStrokePath(context);
    CGFloat dashes[] = {2 * unit, 9 * unit};
    CGContextSetLineDash(context, 0, dashes, 2);
    CGContextAddPath(context, rest);
    CGContextStrokePath(context);
    CGContextSetLineDash(context, 0, NULL, 0);
    CGPathRelease(drawn);
    CGPathRelease(rest);
    for (NSUInteger index = 1; index + 1 < count; index++) {
        CGPoint center = [self pointForMapPoint:points[index]];
        // The newest point is filled: the one Undo takes away.
        CGFloat radius = (index + 2 == count ? 7 : 5) * unit;
        CGContextSetFillColorWithColor(context, (index + 2 == count ? _line : _casing).CGColor);
        CGContextSetStrokeColorWithColor(context, (index + 2 == count ? _casing : _line).CGColor);
        CGContextSetLineWidth(context, 2.5 * unit);
        CGContextAddEllipseInRect(context, CGRectMake(center.x - radius, center.y - radius, 2 * radius, 2 * radius));
        CGContextDrawPath(context, kCGPathFillStroke);
    }
}
@end

#pragma mark - Drawing

@implementation MapPickerViewController (LSRouteDraw)

- (BOOL)isDrawingPath { return self.drawPoints != nil; }

- (NSUInteger)drawnPointCount { return self.drawPoints.length / sizeof(CLLocationCoordinate2D); }

- (void)buildDrawBar {
    if (self.drawBar) return;
    self.drawLabel = LSLabel(@"", UIFontTextStyleFootnote);
    self.drawLabel.font = LSFont(UIFontTextStyleFootnote, UIFontWeightSemibold, 22);
    self.drawLabel.textAlignment = NSTextAlignmentCenter;
    UIButton *cancel = LSTextButton(@"Cancel", nil);
    cancel.accessibilityHint = @"Stops drawing and leaves the line as it was.";
    [cancel addTarget:self action:@selector(cancelDrawingTapped) forControlEvents:UIControlEventTouchUpInside];
    self.drawUndoButton = LSIconButton(@"arrow.uturn.backward", @"Undo last point");
    [self.drawUndoButton addTarget:self action:@selector(undoDrawnPoint) forControlEvents:UIControlEventTouchUpInside];
    UIButton *done = LSTextButton(@"Done", nil);
    done.accessibilityHint = @"Uses this path and builds the route.";
    [done addTarget:self action:@selector(finishDrawing) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = LSRow(@[cancel, self.drawUndoButton, done], 12);
    buttons.distribution = UIStackViewDistributionEqualSpacing;
    UIView *bar = LSGlassPanel(LSStack(@[self.drawLabel, buttons], 2), 18, 10);
    LSSetPanelGround(bar, 0.6);
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.mapContainer addSubview:bar];
    UILayoutGuide *guide = self.mapVisibleGuide;
    NSLayoutConstraint *width = [bar.widthAnchor constraintEqualToConstant:300];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [bar.centerXAnchor constraintEqualToAnchor:guide.centerXAnchor],
        // Above the Maps logo and legal link.
        [bar.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-18],
        [bar.leadingAnchor constraintGreaterThanOrEqualToAnchor:guide.leadingAnchor],
        width
    ]];
    self.drawBar = bar;
}

- (void)beginDrawingFrom:(MKPointAnnotation *)from to:(MKPointAnnotation *)to points:(NSData *)points title:(NSString *)title {
    if (!from || !to || self.closed) return;
    [self finishDrawing];
    [self cancelDirections];
    self.drawFrom = from;
    self.drawTo = to;
    self.drawPoints = points ? [points mutableCopy] : [NSMutableData data];
    [self buildDrawBar];
    [self setRouteLineDimmed:YES];
    self.drawBar.hidden = NO;
    [self updateMapHint];
    [self refreshDrawing];
    [self updateDrawLabel];
    // The planner makes room for the map, and comes back afterwards.
    self.sheetBeforeDrawing = self.sheetHeight;
    [self setSheetHeight:LSSheetLow animated:YES];
    [self focusMapOnDrawing];
    LSHapticSelection();
    LSAnnounce([NSString stringWithFormat:@"Drawing %@. Tap the map along the way, in order, then Done.", title]);
    if (UIAccessibilityIsVoiceOverRunning()) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.drawLabel);
}

- (void)focusMapOnDrawing {
    MKMapRect rect = MKMapRectNull;
    const CLLocationCoordinate2D *drawn = self.drawPoints.bytes;
    NSUInteger count = [self drawnPointCount];
    for (NSUInteger index = 0; index < count + 2; index++) {
        MKMapPoint point = MKMapPointForCoordinate(index == 0 ? self.drawFrom.coordinate : (index == 1 ? self.drawTo.coordinate : drawn[index - 2]));
        rect = MKMapRectUnion(rect, MKMapRectMake(point.x, point.y, 0, 0));
    }
    // Close enough to draw through a building, and never closer than the map has detail for.
    double least = 80 * MKMapPointsPerMeterAtLatitude(self.drawFrom.coordinate.latitude);
    rect = MKMapRectInset(rect, -MAX(0, least - MKMapRectGetWidth(rect)) / 2, -MAX(0, least - MKMapRectGetHeight(rect)) / 2);
    // Room for the bar over the lower part of the map.
    rect.size.height *= 1.45;
    [self focusMapOnRect:rect animated:LSMapAnimationsEnabled()];
}

- (void)updateDrawLabel {
    NSUInteger count = [self drawnPointCount];
    self.drawLabel.text = count == 0 ? @"Tap along the way, in order"
        : (count >= kLSMaximumDrawnPoints ? @"That is the most points a drawn line can have"
                                          : [NSString stringWithFormat:@"%lu %@ · tap to add more", (unsigned long)count, count == 1 ? @"point" : @"points"]);
    self.drawUndoButton.enabled = count > 0;
}

- (void)refreshDrawing {
    if (self.drawOverlay) [self.mapView removeOverlay:self.drawOverlay];
    self.drawOverlay = nil;
    if (!self.isDrawingPath) return;
    NSMutableData *line = [NSMutableData data];
    CLLocationCoordinate2D from = self.drawFrom.coordinate, to = self.drawTo.coordinate;
    [line appendBytes:&from length:sizeof from];
    [line appendData:self.drawPoints];
    [line appendBytes:&to length:sizeof to];
    self.drawOverlay = [[LSDrawOverlay alloc] initWithCoordinates:line.bytes count:line.length / sizeof(CLLocationCoordinate2D)];
    [self.mapView addOverlay:self.drawOverlay];
}

- (MKOverlayRenderer *)drawRendererForOverlay:(id<MKOverlay>)overlay {
    if (![(NSObject *)overlay isKindOfClass:LSDrawOverlay.class]) return nil;
    return [[LSDrawRenderer alloc] initWithOverlay:overlay traits:self.mapView.traitCollection];
}

- (void)addDrawnPoint:(CLLocationCoordinate2D)coordinate {
    if (!self.isDrawingPath || !CLLocationCoordinate2DIsValid(coordinate)) return;
    NSUInteger count = [self drawnPointCount];
    if (count >= kLSMaximumDrawnPoints) { LSHapticWarning(); LSAnnounce(self.drawLabel.text); return; }
    [self.drawPoints appendBytes:&coordinate length:sizeof coordinate];
    [self refreshDrawing];
    [self updateDrawLabel];
    LSAnnounce([NSString stringWithFormat:@"Point %lu added", (unsigned long)count + 1]);
}

- (void)undoDrawnPoint {
    NSUInteger count = [self drawnPointCount];
    if (count == 0) return;
    self.drawPoints.length = (count - 1) * sizeof(CLLocationCoordinate2D);
    LSHapticSelection();
    [self refreshDrawing];
    [self updateDrawLabel];
    LSAnnounce([NSString stringWithFormat:@"Point %lu removed", (unsigned long)count]);
}

- (void)endDrawing {
    self.drawPoints = nil;
    self.drawFrom = nil;
    self.drawTo = nil;
    self.drawBar.hidden = YES;
    [self refreshDrawing];
    [self setRouteLineDimmed:NO];
    [self updateMapHint];
    [self setSheetHeight:self.sheetBeforeDrawing animated:YES];
}

- (void)cancelDrawingTapped {
    if (!self.isDrawingPath) return;
    [self endDrawing];
    LSHapticSelection();
    LSAnnounce(@"Drawing canceled. The line is as it was.");
    // Starting to draw stopped a lookup that was still running.
    if (!self.fetchedRoute) [self fetchRoute];
    else if (self.visitWaitsForDrawing) [self rebuildAfterVisitChange];
    self.visitWaitsForDrawing = NO;
}

- (BOOL)keepDrawing {
    if (!self.isDrawingPath) return NO;
    NSData *points = [self.drawPoints copy];
    MKPointAnnotation *from = self.drawFrom, *to = self.drawTo;
    [self endDrawing];
    return [self storeDrawnPoints:points from:from to:to];
}

- (void)finishDrawing {
    if (!self.isDrawingPath) return;
    // Starting to draw stopped a lookup that was still running.
    if ([self keepDrawing] || !self.fetchedRoute) [self rebuildAfterDrawing];
    else if (self.visitWaitsForDrawing) [self rebuildAfterVisitChange];
    self.visitWaitsForDrawing = NO;
}
@end
