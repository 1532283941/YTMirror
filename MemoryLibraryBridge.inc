// Native settings entry, independent system-inherited SwiftUI presentation.
static NSString *const MirrorEntryTitle = @"Mirror Memory";
static NSString *const MirrorEntryIdentifier = @"YTMirror.Memory.Entry";
static __weak UIViewController *MirrorMemoryPage;
static __weak UIViewController *MirrorLatestSettings;
static char MirrorEntryBoundKey;

static BOOL MirrorIsSettingsController(id value) {
    Class settings=NSClassFromString(@"YTSettingsViewController");
    Class picker=NSClassFromString(@"YTSettingsPickerViewController");
    return (settings && [value isKindOfClass:settings]) || (picker && [value isKindOfClass:picker]);
}

static BOOL MirrorSettingsVisible(UIViewController *source) {
    if (!NSThread.isMainThread || !MirrorIsSettingsController(source) || !source.viewIfLoaded.window ||
        source.isBeingDismissed || source.isBeingPresented || source.presentedViewController) return NO;
    UINavigationController *nav=source.navigationController;
    if (!nav) return YES;
    if (nav.presentedViewController) return NO;
    for (UIViewController *vc=source;vc;vc=vc.parentViewController)
        if (vc==nav.topViewController) return YES;
    return NO;
}

// A settings item may be cached and reused after the original controller is
// destroyed. Resolve the current owner from the actual tapped sender.
static UIViewController *MirrorEntrySource(id sender, UIViewController *fallback) {
    if ([sender isKindOfClass:UIView.class]) {
        for (UIResponder *r=sender; r; r=r.nextResponder) {
            if (![r isKindOfClass:UIViewController.class]) continue;
            for (UIViewController *vc=(UIViewController *)r;vc;vc=vc.parentViewController)
                if (MirrorSettingsVisible(vc)) return vc;
        }
    }
    // The section rebuild can precede the actual tap; prefer the current
    // known settings owner only when it belongs to the same displayed tree.
    UIViewController *latest=MirrorLatestSettings;
    if (MirrorSettingsVisible(latest) && [sender isKindOfClass:UIView.class]) {
        UIView *view=sender;
        UIView *root=latest.navigationController.topViewController.viewIfLoaded ?: latest.viewIfLoaded;
        if (root.window==view.window && (view==root || [view isDescendantOfView:root])) return latest;
    }
    return MirrorSettingsVisible(fallback)?fallback:nil;
}

static NSArray *MirrorLibraryRows(void) {
    NSMutableArray *rows=[NSMutableArray array];
    for (NSString *videoID in MirrorOrderedIDs()) {
        NSDictionary *record=MirrorRecords()[videoID];
        NSString *title=[record[@"title"] isKindOfClass:NSString.class] && [record[@"title"] length]
            ? record[@"title"] : @"视频信息未记录";
        NSString *author=[record[@"author"] isKindOfClass:NSString.class] ? record[@"author"] : @"";
        NSURL *file=MirrorPosterFile(record);
        NSString *path=file.path ?: @"";
        NSDictionary *attributes=path.length?[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil]:nil;
        NSString *version=attributes?[NSString stringWithFormat:@"%@:%@",attributes[NSFileModificationDate],attributes[NSFileSize]]:@"missing";
        [rows addObject:@{@"id":videoID, @"title":title, @"author":author,
                          @"posterPath":path, @"posterVersion":version}];
    }
    return rows.copy;
}

static void MirrorLibraryForget(NSArray *identifiers) {
    if (!NSThread.isMainThread || ![identifiers isKindOfClass:NSArray.class]) return;
    NSMutableOrderedSet<NSString *> *valid=[NSMutableOrderedSet orderedSet];
    for (id identifier in identifiers)
        if ([identifier isKindOfClass:NSString.class] && IsVideoRemembered(identifier))
            [valid addObject:identifier];
    if (valid.count) MirrorForget(valid.array);
}

// Resolve only our tapped model in the current native collection. Never
// clear a selection in a different section or on a recycled unrelated cell.
static NSIndexPath *MirrorEntryPath(UICollectionView *collection, UIViewController *source, id item) {
    if (!collection || !item || !source) return nil;
    for (id owner in @[collection.dataSource?:NSNull.null,collection.delegate?:NSNull.null,
                       Get(source,@"collectionViewController")?:NSNull.null]) {
        NSArray *sections=Get(owner,@"sectionControllers");
        if (![sections isKindOfClass:NSArray.class]) continue;
        for (NSUInteger section=0;section<sections.count;section++) {
            NSArray *items=Get(sections[section],@"items");
            if (![items isKindOfClass:NSArray.class]) continue;
            NSUInteger row=[items indexOfObjectIdenticalTo:item];
            if (row!=NSNotFound && section<(NSUInteger)collection.numberOfSections &&
                row<(NSUInteger)[collection numberOfItemsInSection:section])
                return [NSIndexPath indexPathForItem:row inSection:section];
        }
    }
    return nil;
}

// During the dismissal animation the settings screen is still presenting
// our modal. Validate the exact source tree instead of requiring "no modal".
static BOOL MirrorEntryFeedbackSourceIsCurrent(UIViewController *source, UICollectionView *collection, BOOL starting) {
    if (!MirrorIsSettingsController(source) || !collection.window) return NO;
    UIView *sourceView=source.viewIfLoaded;
    UIView *root=source.navigationController.topViewController.viewIfLoaded ?: sourceView;
    if (!sourceView.window || sourceView.window!=collection.window ||
        root.window!=collection.window || source.isBeingDismissed ||
        !(collection==root || [collection isDescendantOfView:root])) return NO;
    if (!starting) return MirrorSettingsVisible(source);
    return MirrorMemoryPage.presentingViewController!=nil;
}

static void MirrorEntryClearFeedback(UIViewController *source, UICollectionView *collection, id item, BOOL starting) {
    if (!MirrorEntryFeedbackSourceIsCurrent(source,collection,starting)) return;
    @try {
        NSIndexPath *path=MirrorEntryPath(collection,source,item);
        if (!path) return;
        UICollectionViewCell *cell=[collection cellForItemAtIndexPath:path];
        if ([collection.indexPathsForSelectedItems containsObject:path])
            [collection deselectItemAtIndexPath:path animated:starting];
        if (!starting) {
            if (cell.selected) cell.selected=NO;
            if (cell.highlighted) cell.highlighted=NO;
        }
    } @catch (__unused NSException *error) {}
}

// End selection in the native tap callback, before presenting the modal.
// Do not touch highlight, alpha, ink, animations or selectBlock return value.
// If model identity cannot be verified, keep the dismissal fallback.
static void MirrorEntryDeselectBeforePresent(UIViewController *source, UICollectionView *collection, id item) {
    if (!MirrorEntryFeedbackSourceIsCurrent(source,collection,NO)) return;
    @try {
        NSIndexPath *path=MirrorEntryPath(collection,source,item);
        if (path && [collection.indexPathsForSelectedItems containsObject:path])
            [collection deselectItemAtIndexPath:path animated:YES];
    } @catch (__unused NSException *error) {}
}

static UICollectionView *MirrorEntryCollection(id sender) {
    if (![sender isKindOfClass:UIView.class]) return nil;
    for (UIView *view=sender;view;view=view.superview)
        if ([view isKindOfClass:UICollectionView.class]) return (UICollectionView *)view;
    return nil;
}

// A full-screen modal is isolated from the native settings navigation
// controller. Inherit traits automatically, as FrameStep does; no extra
// child layer, temporary navigation gesture state, or theme listener.
static BOOL MirrorPresentSwiftUI(UIViewController *source, id sender, id entryItem) {
    if (MirrorMemoryPage && (MirrorMemoryPage.presentingViewController || MirrorMemoryPage.isBeingPresented))
        return YES;
    if (!MirrorSettingsVisible(source)) return NO;
    Class factory=NSClassFromString(@"YTMirrorMemoryLibraryFactory");
    SEL make=NSSelectorFromString(@"makeWithSnapshot:forget:fetchPoster:onWillExit:onExit:");
    if (!MirrorMethodSignature(factory,make,7,'@')) return NO;
    UIViewController *presenter=source;
    if (!presenter.viewIfLoaded.window || presenter.presentedViewController) return NO;
    __weak UIViewController *weakSource=source;
    __weak UICollectionView *weakCollection=MirrorEntryCollection(sender);
    __weak id weakItem=entryItem;
    MirrorEntryDeselectBeforePresent(source,weakCollection,entryItem);
    @try {
        NSArray *(^snapshot)(void)=[^NSArray *{ return MirrorLibraryRows(); } copy];
        void (^forget)(NSArray *)=[^(NSArray *ids){ MirrorLibraryForget(ids); } copy];
        void (^fetchPoster)(NSString *)=[^(NSString *identifier){
            if (NSThread.isMainThread && [identifier isKindOfClass:NSString.class] && IsVideoRemembered(identifier))
                MirrorFetchPoster(identifier);
        } copy];
        void (^onWillExit)(void)=[^{
            MirrorEntryClearFeedback(weakSource,weakCollection,weakItem,YES);
        } copy];
        void (^onExit)(void)=[^{
            MirrorMemoryPage=nil;
            MirrorEntryClearFeedback(weakSource,weakCollection,weakItem,NO);
        } copy];
        UIViewController *page=((id(*)(id,SEL,id,id,id,id,id))objc_msgSend)(factory,make,snapshot,forget,fetchPoster,onWillExit,onExit);
        if (![page isKindOfClass:UIViewController.class]) return NO;
        MirrorMemoryPage=page;
        [presenter presentViewController:page animated:YES completion:nil];
        if (page.presentingViewController || presenter.presentedViewController==page) return YES;
    } @catch (__unused NSException *error) {}
    MirrorMemoryPage=nil;
    return NO;
}

static BOOL MirrorInstallEntryRouting(void) {
    static BOOL installed;
    if (installed) return YES;
    Class cls=NSClassFromString(@"YTSettingsViewController");
    SEL make=NSSelectorFromString(@"createItemFromSectionController:categoryId:");
    Method method=class_getInstanceMethod(cls,make);
    if (!MirrorHookSignature(method,4,'@') || !IsObjectArgument(method,2) ||
        !MirrorIntegerArgument(method,3)) return NO;
    IMP original=method_getImplementation(method);
    IMP hook=imp_implementationWithBlock(^id(UIViewController *self,id section,NSUInteger category) {
        id item=((id(*)(id,SEL,id,NSUInteger))original)(self,make,section,category);
        if (category!=MirrorSettingsCategory || !item || !NSThread.isMainThread) return item;
        MirrorLatestSettings=self;
        if (objc_getAssociatedObject(item,&MirrorEntryBoundKey)) return item;
        Class itemClass=NSClassFromString(@"YTSettingsSectionItem");
        if (!itemClass || ![item isKindOfClass:itemClass]) return item;
        SEL getter=NSSelectorFromString(@"selectBlock"), setter=NSSelectorFromString(@"setSelectBlock:");
        Method get=class_getInstanceMethod([item class],getter), set=class_getInstanceMethod([item class],setter);
        if (!MirrorHookSignature(get,2,'@') || !MirrorHookSignature(set,3,'v') || !IsObjectArgument(set,2)) return item;
        @try {
            if ([Get(item,@"accessibilityIdentifier") isEqual:MirrorEntryIdentifier]) return item;
            char returnType[16], blockType[16];
            method_getReturnType(get,returnType,sizeof(returnType));
            method_getArgumentType(set,2,blockType,sizeof(blockType));
            if (strcmp(returnType,"@?") || strcmp(blockType,"@?")) return item;
            // The reference header declares BOOL (^)(YTSettingsCell *, NSUInteger).
            BOOL (^nativeSelect)(id,NSUInteger)=((id(*)(id,SEL))objc_msgSend)(item,getter);
            if (!nativeSelect) return item;
            __weak UIViewController *weakOwner=self;
            __weak id weakEntryItem=item;
            BOOL (^select)(id,NSUInteger)=[^BOOL(id cell,NSUInteger index) {
                UIViewController *owner=MirrorEntrySource(cell,weakOwner);
                // No native navigation push occurred: allow the host row to end its selection.
                if (MirrorPresentSwiftUI(owner,cell,weakEntryItem)) return NO;
                return nativeSelect(cell,index);
            } copy];
            ((void(*)(id,SEL,id))objc_msgSend)(item,setter,select);
            objc_setAssociatedObject(item,&MirrorEntryBoundKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } @catch (__unused NSException *error) {
        }
        return item;
    });
    InstallHook(cls,make,method,hook);
    installed=YES;
    return YES;
}

static id MirrorMemoryEntryItem(UIViewController *settings) {
    Class cls=NSClassFromString(@"YTSettingsSectionItem");
    SEL make=NSSelectorFromString(@"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (!MirrorMethodSignature(cls,make,6,'@')) return nil;
    __weak UIViewController *weakSettings=settings;
    __block __weak id weakEntryItem=nil;
    BOOL (^select)(id,NSUInteger)=[^BOOL(id cell,__unused NSUInteger index) {
        UIViewController *source=MirrorEntrySource(cell,weakSettings);
        MirrorPresentSwiftUI(source,cell,weakEntryItem);
        return NO;
    } copy];
    @try {
        id item=((id(*)(id,SEL,id,id,id,id))objc_msgSend)(cls,make,MirrorEntryTitle,MirrorEntryIdentifier,nil,select);
        weakEntryItem=item;
        return item;
    } @catch (__unused NSException *error) { return nil; }
}
