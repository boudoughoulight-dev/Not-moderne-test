// MeteoWidget 6.5.0 - widgets style iOS 18 pour iOS 9 (SpringBoard, armv7)
// - NOUVEAU : widget Batterie facon iOS 18 - fond sombre, anneaux verts avec l'icone de l'appareil, disposition adaptee au nombre d'appareils (plus d'espace vide)
// - NOUVEAU : widget Controles redessine - Petit = 4 icones en 2x2, Moyen = une ligne avec les noms, Grand = 4 tuiles avec l'etat
// - CORRIGE : rotation de l'iPad - portrait et paysage ont chacun leur mise en page ; un widget ne sort plus jamais de la grille
// - NOUVEAU : choix des widgets facon iOS 18 (liste, apercu glissant Petit / Moyen / Grand, bouton « Ajouter le widget »)
// - NOUVEAU : une couleur par widget, modifiable (bouton palette en mode edition, 10 couleurs + couleur d'origine)
// - NOUVEAU : une seule horloge, facon iOS (cadran qui remplit le widget, graduations, 12-3-6-9, aiguilles effilees, trotteuse orange)
// - widgets sur TOUTES les pages de l'ecran d'accueil, 5 widgets maximum par page
// - mode edition (tremblement d'iOS) : bouton « Edit » (style iOS 18) toujours visible en haut a gauche -> menu : choisir un widget + Personnaliser
// - appui long sur un widget : edition ; glisser pour deplacer ; poignees d'angle (style iOS 18) pour agrandir
//   (+1 place d'app a chaque cran, 2 places max de chaque cote) ; tout le contenu grandit avec le widget
// - option « Liberer la place » : les icones sont poussees hors des cases occupees par les widgets
// - 11 widgets : Meteo, Previsions, Musique, Horloge, Date, Mois, Batterie, Stockage, Memoire, Lune, Nouvel An
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <mach/mach.h>
#include <unistd.h>
#include <dlfcn.h>
#import <objc/message.h>
#import <ImageIO/ImageIO.h>

static NSString *const kMWCity = @"Libreville";
static const double kMWLat = 0.4162;
static const double kMWLon = 9.4673;
static const CGFloat kMWBaseW = 170.0;       // taille de reference du contenu
static const CGFloat kMWBaseH = 148.0;
static const CGFloat kMWTop = 62.0;
static const CGFloat kMWInsetX = 10.0;       // marge a gauche/droite : un widget ne touche jamais une icone
static const CGFloat kMWUpOff = 6.0;         // le widget commence un peu au-dessus de la ligne d'icones
static const CGFloat kMWDownOff = 18.0;      // et s'arrete avant la ligne suivante
static const NSUInteger kMWMax = 5;          // widgets max par page
static NSString *const kMWDir = @"/var/mobile/Library/MeteoWidget";
static NSString *const kMWCache = @"/var/mobile/Library/MeteoWidget/cache.plist";
static NSString *const kMWTypesPath = @"/var/mobile/Library/MeteoWidget/widgets.plist";
static NSString *const kMWOptions = @"/var/mobile/Library/MeteoWidget/options.plist";

@class MWWidgetView;
@class MWManager;
@class MWPage;

@interface SBIconListView : UIView
- (CGPoint)originForIconAtIndex:(NSUInteger)index;
- (void)layoutIconsNow;
- (NSUInteger)iconColumnsForCurrentOrientation;
- (NSUInteger)iconRowsForCurrentOrientation;
@end

@interface SBIconController : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isEditing;
- (void)setIsEditing:(BOOL)editing;
@end

static NSMutableDictionary *gPages = nil;    // @(numero de page) -> MWPage
static NSMutableArray *gSaved = nil;         // widgets sauvegardes (dictionnaires)
static BOOL gEditing = NO;
static int gBurst = 0;   // nombre de verifications rapides restantes apres un reveil / deverrouillage
static void MWWakeCB(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef ui) { gBurst = 10; }
static BOOL gSBEditAPI = NO;
static BOOL gBypass = NO;                    // appel interne : position d'origine des icones
static BOOL gPush = YES;                     // option : pousser les icones hors des cases des widgets
static BOOL gPushAPI = NO;                   // la methode de placement des icones existe sur cet iOS
static BOOL gDragging = NO;
static UIView *gPicker = nil;
static __weak MWPage *gPickerPage = nil;
static MWManager *gMgr = nil;
static NSUInteger gTicks = 0;
static BOOL gPlaceReady = YES;               // NO tant que la ville de l'iPad n'est pas trouvee
static UIView *gGallery = nil;
static NSArray *gGalPaths = nil;             // toutes les photos
static NSUInteger gGalShown = 0;             // combien de miniatures sont deja posees
static __weak UIScrollView *gGalScroll = nil;
static UIView *gColorPanel = nil;
static __weak id gColorTarget = nil;
static __weak MWWidgetView *gGalleryTarget = nil;
static double gLat = kMWLat;                 // position utilisee pour la meteo (Libreville par defaut)
static double gLon = kMWLon;
static NSString *gCity = nil;
static NSString *const kMWPlace = @"/var/mobile/Library/MeteoWidget/place.plist";

static __weak UIScrollView *gLockedScroll = nil;

// ---------- journal ----------
static void MWLog(NSString *s) {
    @try {
        [[NSFileManager defaultManager] createDirectoryAtPath:kMWDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [kMWDir stringByAppendingPathComponent:@"log.txt"];
        NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        if ([a fileSize] > 60000) [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], s];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!h) { [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]; return; }
        [h seekToEndOfFile];
        [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    } @catch (...) {}
}

// ---------- langue, region et heure de l'iPad ----------
// les textes sont ecrits en francais ; MWL les traduit selon la langue de l'iPad (fr, en, es ; autres langues -> anglais)
static NSString *MWL(NSString *fr) {
    static NSDictionary *en = nil, *es = nil;
    static NSString *lang = nil;
    if (!lang) {
        NSString *l = [[NSLocale preferredLanguages] firstObject] ?: @"en";
        lang = [[[l componentsSeparatedByString:@"-"] firstObject] lowercaseString];
        en = @{@"Météo": @"Weather", @"Prévisions": @"Forecast", @"Musique": @"Music", @"Horloge": @"Clock", @"Date": @"Date", @"Mois": @"Month",
               @"Photo": @"Photo", @"Photos": @"Photos", @"Modifier": @"Edit", @"Batterie": @"Battery", @"Batteries": @"Batteries", @"Stockage": @"Storage",
               @"Mémoire (RAM)": @"Memory (RAM)", @"Lune": @"Moon", @"Nouvel An": @"New Year",
               @"Ciel dégagé": @"Clear sky", @"Plutôt dégagé": @"Mostly clear", @"Peu nuageux": @"Partly cloudy", @"Couvert": @"Overcast",
               @"Brouillard": @"Fog", @"Bruine": @"Drizzle", @"Pluie": @"Rain", @"Neige": @"Snow", @"Averses": @"Showers",
               @"Averses de neige": @"Snow showers", @"Orage": @"Thunderstorm", @"Chargement...": @"Loading...",
               @"Hors ligne (dernière météo)": @"Offline (last weather)", @"Mise à jour": @"Updated", @"Météo indisponible": @"Weather unavailable",
               @"Pas de prévisions": @"No forecast", @"Chargée": @"Charged", @"En charge": @"Charging", @"Sur batterie": @"On battery",
               @"libres sur": @"free of", @"Go": @"GB", @"Mo": @"MB", @"Max": @"Hi", @"Min": @"Lo", @"jour restant": @"day left",
               @"jours restants": @"days left", @"Nouvelle lune": @"New moon", @"Pleine lune": @"Full moon", @"Lune croissante": @"Waxing moon",
               @"Lune décroissante": @"Waning moon", @"Rien en lecture": @"Nothing playing", @"Indisponible": @"Unavailable",
               @"Touche pour choisir une photo": @"Tap to choose a photo", @"Widgets": @"Widgets", @"Aucune photo trouvée": @"No photos found",
               @"5 widgets maximum sur cette page (mémoire de l'iPad 2). Supprime-en un d'abord.": @"5 widgets maximum on this page (iPad 2 memory). Remove one first.",
               @"Tous les widgets sont déjà sur cette page.": @"All widgets are already on this page.",
               @"Personnaliser : libérer la place": @"Customize: make room for widgets", @"Couleur": @"Color", @"Original": @"Original", @"Petit": @"Small", @"Moyen": @"Medium", @"Grand": @"Large", @"Ajouter le widget": @"Add Widget", @"Pas assez de place": @"Not enough room", @"Déjà sur cette page": @"Already on this page", @"Général": @"General", @"Widgets activés": @"Widgets", @"Apps": @"Apps"};
        es = @{@"Météo": @"Clima", @"Prévisions": @"Pronóstico", @"Musique": @"Música", @"Horloge": @"Reloj", @"Date": @"Fecha", @"Mois": @"Mes",
               @"Photo": @"Foto", @"Photos": @"Fotos", @"Modifier": @"Editar", @"Batterie": @"Batería", @"Batteries": @"Baterías", @"Stockage": @"Almacenamiento",
               @"Mémoire (RAM)": @"Memoria (RAM)", @"Lune": @"Luna", @"Nouvel An": @"Año Nuevo",
               @"Ciel dégagé": @"Despejado", @"Plutôt dégagé": @"Mayormente despejado", @"Peu nuageux": @"Parcialmente nublado", @"Couvert": @"Nublado",
               @"Brouillard": @"Niebla", @"Bruine": @"Llovizna", @"Pluie": @"Lluvia", @"Neige": @"Nieve", @"Averses": @"Chubascos",
               @"Averses de neige": @"Chubascos de nieve", @"Orage": @"Tormenta", @"Chargement...": @"Cargando...",
               @"Hors ligne (dernière météo)": @"Sin conexión (último dato)", @"Mise à jour": @"Actualizado", @"Météo indisponible": @"Clima no disponible",
               @"Pas de prévisions": @"Sin pronóstico", @"Chargée": @"Cargada", @"En charge": @"Cargando", @"Sur batterie": @"Con batería",
               @"libres sur": @"libres de", @"Go": @"GB", @"Mo": @"MB", @"Max": @"Máx", @"Min": @"Mín", @"jour restant": @"día restante",
               @"jours restants": @"días restantes", @"Nouvelle lune": @"Luna nueva", @"Pleine lune": @"Luna llena", @"Lune croissante": @"Luna creciente",
               @"Lune décroissante": @"Luna menguante", @"Rien en lecture": @"Nada en reproducción", @"Indisponible": @"No disponible",
               @"Touche pour choisir une photo": @"Toca para elegir una foto", @"Widgets": @"Widgets", @"Aucune photo trouvée": @"No se encontraron fotos",
               @"5 widgets maximum sur cette page (mémoire de l'iPad 2). Supprime-en un d'abord.": @"Máximo 5 widgets en esta página (memoria del iPad 2). Elimina uno primero.",
               @"Tous les widgets sont déjà sur cette page.": @"Todos los widgets ya están en esta página.",
               @"Personnaliser : libérer la place": @"Personalizar: hacer espacio", @"Couleur": @"Color", @"Original": @"Original", @"Petit": @"Pequeño", @"Moyen": @"Mediano", @"Grand": @"Grande", @"Ajouter le widget": @"Añadir widget", @"Pas assez de place": @"No hay espacio suficiente", @"Déjà sur cette page": @"Ya está en esta página", @"Général": @"General", @"Widgets activés": @"Widgets", @"Apps": @"Apps"};
        NSMutableDictionary *men = [en mutableCopy], *mes = [es mutableCopy];
        [men addEntriesFromDictionary:@{@"Contrôles": @"Controls", @"Horloge mondiale": @"World clock", @"Activé": @"On", @"Désactivé": @"Off", @"Luminosité": @"Brightness",
                                        @"Rotation": @"Rotation", @"Avion": @"Airplane", @"Aujourd'hui": @"Today", @"Hier": @"Yesterday", @"Demain": @"Tomorrow"}];
        [mes addEntriesFromDictionary:@{@"Contrôles": @"Controles", @"Horloge mondiale": @"Reloj mundial", @"Activé": @"Activado", @"Désactivé": @"Desactivado", @"Luminosité": @"Brillo",
                                        @"Rotation": @"Rotación", @"Avion": @"Avión", @"Aujourd'hui": @"Hoy", @"Hier": @"Ayer", @"Demain": @"Mañana"}];
        en = men;
        es = mes;
    }
    if ([lang isEqualToString:@"fr"]) return fr;
    NSString *r = [lang isEqualToString:@"es"] ? es[fr] : nil;
    return r ?: (en[fr] ?: fr);
}

// Fahrenheit dans les pays qui l'utilisent (selon la region de l'iPad)
static BOOL MWFahrenheit(void) {
    NSString *cc = [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode];
    return [@[@"US", @"BS", @"BZ", @"KY", @"PW", @"FM", @"MH", @"LR"] containsObject:cc ?: @""];
}

static int MWT(double celsius) { return (int)lround(MWFahrenheit() ? celsius * 9.0 / 5.0 + 32.0 : celsius); }

// heure au format de l'iPad (24 h ou 12 h)
static NSString *MWTimeFormat(void) {
    return [NSDateFormatter dateFormatFromTemplate:@"jmm" options:0 locale:[NSLocale currentLocale]] ?: @"HH:mm";
}

static NSString *MWDateTpl(NSString *tpl) {
    return [NSDateFormatter dateFormatFromTemplate:tpl options:0 locale:[NSLocale currentLocale]] ?: tpl;
}

// initiales des jours de la semaine, dans la langue de l'iPad, en commencant par le 1er jour de la semaine
static NSString *MWWeekHeader(NSInteger fw) {
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale currentLocale];
    NSArray *sy = f.shortWeekdaySymbols;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSInteger i = 0; i < 7 && sy.count == 7; i++) {
        NSString *x = [sy[(fw - 1 + i) % 7] stringByReplacingOccurrencesOfString:@"." withString:@""];
        if (x.length > 2) x = [x substringToIndex:2];
        [parts addObject:[[x capitalizedString] stringByPaddingToLength:2 withString:@" " startingAtIndex:0]];
    }
    return [[parts componentsJoinedByString:@" "] stringByAppendingString:@"\n"];
}

// ---------- types de widgets ----------
// ---------- widgets d'apps : icone, badge, un toucher ouvre l'app ----------
__attribute__((unused)) static NSArray *MWAppIDs(void) {
    return @[@"com.apple.MobileSMS", @"com.apple.mobilemail", @"com.apple.mobilephone", @"com.apple.mobilesafari", @"com.apple.mobilecal",
             @"com.apple.mobilenotes", @"com.apple.reminders", @"com.apple.Maps", @"com.apple.camera", @"com.apple.mobileslideshow",
             @"com.apple.Music", @"com.apple.facetime", @"com.apple.MobileAddressBook", @"com.apple.AppStore", @"com.apple.Preferences",
             @"com.apple.mobiletimer", @"com.apple.weather", @"com.apple.Health", @"com.apple.iBooks", @"com.apple.Passbook",
             @"com.apple.stocks", @"com.apple.videos",
             @"com.spotify.client", @"net.whatsapp.WhatsApp", @"com.google.Gmail", @"com.google.ios.youtube", @"com.google.chrome.ios",
             @"com.hammerandchisel.discord", @"ph.telegra.Telegraph", @"com.burbn.instagram", @"com.facebook.Facebook",
             @"com.facebook.Messenger", @"com.atebits.Tweetie2", @"com.toyopagroup.picaboo", @"com.zhiliaoapp.musically",
             @"pinterest", @"com.github.stable", @"com.google.Maps"];
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
#pragma clang diagnostic ignored "-Wundeclared-selector"
static id MWSBApp(NSString *bid) {
    @try {
        Class c = NSClassFromString(@"SBApplicationController");
        if (!c || ![c respondsToSelector:@selector(sharedInstance)]) return nil;
        id ctl = [c performSelector:@selector(sharedInstance)];
        SEL s1 = NSSelectorFromString(@"applicationWithBundleIdentifier:");
        SEL s2 = NSSelectorFromString(@"applicationWithDisplayIdentifier:");
        if ([ctl respondsToSelector:s1]) return [ctl performSelector:s1 withObject:bid];
        if ([ctl respondsToSelector:s2]) return [ctl performSelector:s2 withObject:bid];
    } @catch (...) {}
    return nil;
}

static NSString *MWAppName(NSString *bid) {
    @try {
        id app = MWSBApp(bid);
        id n = app ? [app valueForKey:@"displayName"] : nil;
        if ([n isKindOfClass:[NSString class]] && [n length]) return n;
    } @catch (...) {}
    return [[bid componentsSeparatedByString:@"."] lastObject];
}

static NSString *MWAppBadge(NSString *bid) {
    @try {
        id app = MWSBApp(bid);
        id b = app ? [app valueForKey:@"badgeNumberOrString"] : nil;
        if ([b isKindOfClass:[NSNumber class]]) return ([b intValue] > 0 ? [NSString stringWithFormat:@"%d", [b intValue]] : nil);
        if ([b isKindOfClass:[NSString class]] && [b length]) return b;
    } @catch (...) {}
    return nil;
}

static UIImage *MWAppIcon(NSString *bid) {
    @try {
        SEL s = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
        if ([UIImage respondsToSelector:s]) {
            UIImage *im = ((UIImage *(*)(id, SEL, id, int, double))objc_msgSend)([UIImage class], s, bid, 2, (double)[UIScreen mainScreen].scale);
            if (im) return im;
        }
    } @catch (...) {}
    return nil;
}

static void MWLaunchApp(NSString *bid) {
    @try {
        UIApplication *a = [UIApplication sharedApplication];
        SEL s = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
        if ([a respondsToSelector:s]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(a, s, bid, NO);
    } @catch (...) {}
}
#pragma clang diagnostic pop

// ---------- vrais widgets d'apps : Calendrier, Rappels, Notes (bases lues directement), Bourse, Actualites (en ligne) ----------
static BOOL MWIsInfoType(NSString *t) {
    return [@[@"calendrier", @"rappels", @"notes", @"actus"] containsObject:t];
}

typedef int (*MWsqOpen)(const char *, void **, int, const char *);
typedef int (*MWsqPrep)(void *, const char *, int, void **, const char **);
typedef int (*MWsqStep)(void *);
typedef const unsigned char *(*MWsqText)(void *, int);
typedef double (*MWsqDbl)(void *, int);
typedef int (*MWsqType)(void *, int);
typedef int (*MWsqEnd)(void *);

// Lit une base SQLite en lecture seule. Renvoie nil si le fichier ou la requete n'existe pas sur cette version d'iOS.
static NSArray *MWSQL(NSString *path, NSString *sql, int ncols) {
    static void *lib = NULL;
    if (!lib) lib = dlopen("/usr/lib/libsqlite3.dylib", RTLD_LAZY);
    if (!lib) return nil;
    MWsqOpen s_open = (MWsqOpen)dlsym(lib, "sqlite3_open_v2");
    MWsqPrep s_prep = (MWsqPrep)dlsym(lib, "sqlite3_prepare_v2");
    MWsqStep s_step = (MWsqStep)dlsym(lib, "sqlite3_step");
    MWsqText s_text = (MWsqText)dlsym(lib, "sqlite3_column_text");
    MWsqDbl s_dbl = (MWsqDbl)dlsym(lib, "sqlite3_column_double");
    MWsqType s_type = (MWsqType)dlsym(lib, "sqlite3_column_type");
    MWsqEnd s_fin = (MWsqEnd)dlsym(lib, "sqlite3_finalize");
    MWsqEnd s_close = (MWsqEnd)dlsym(lib, "sqlite3_close");
    if (!s_open || !s_prep || !s_step || !s_text || !s_dbl || !s_type || !s_fin || !s_close) return nil;
    void *db = NULL;
    if (s_open(path.UTF8String, &db, 1, NULL) != 0) { if (db) s_close(db); return nil; }
    void *st = NULL;
    NSMutableArray *out = nil;
    if (s_prep(db, sql.UTF8String, -1, &st, NULL) == 0) {
        out = [NSMutableArray array];
        while (s_step(st) == 100) {
            NSMutableArray *row = [NSMutableArray array];
            for (int i = 0; i < ncols; i++) {
                int ty = s_type(st, i);
                if (ty == 5) [row addObject:[NSNull null]];
                else if (ty == 1 || ty == 2) [row addObject:@(s_dbl(st, i))];
                else { const unsigned char *tx = s_text(st, i); [row addObject:(tx ? ([NSString stringWithUTF8String:(const char *)tx] ?: @"") : @"")]; }
            }
            [out addObject:row];
        }
    }
    if (st) s_fin(st);
    s_close(db);
    return out;
}

static NSString *MWHTTP(NSString *url) {
    @try {
        NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:12.0];
        NSData *d = [NSURLConnection sendSynchronousRequest:rq returningResponse:nil error:nil];
        if (d.length) return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    } @catch (...) {}
    return nil;
}

static NSString *MWStr(id x) { return [x isKindOfClass:[NSString class]] ? x : @""; }

// decode les entites HTML/XML (&amp; &#039; &#x27; &#8217; &eacute; ...) d'un titre RSS
static NSString *MWUnescapeHTML(NSString *s) {
    if (!s.length || [s rangeOfString:@"&"].location == NSNotFound) return s;
    static NSDictionary *named = nil;
    if (!named) {
        named = @{@"quot": @"\"", @"apos": @"'", @"lt": @"<", @"gt": @">", @"nbsp": @" ", @"laquo": @"\u00AB", @"raquo": @"\u00BB",
                  @"hellip": @"\u2026", @"ndash": @"\u2013", @"mdash": @"\u2014", @"lsquo": @"\u2018", @"rsquo": @"\u2019",
                  @"ldquo": @"\u201C", @"rdquo": @"\u201D", @"euro": @"\u20AC", @"eacute": @"\u00E9", @"egrave": @"\u00E8",
                  @"ecirc": @"\u00EA", @"agrave": @"\u00E0", @"acirc": @"\u00E2", @"ccedil": @"\u00E7", @"ocirc": @"\u00F4",
                  @"ucirc": @"\u00FB", @"ugrave": @"\u00F9", @"icirc": @"\u00EE", @"iuml": @"\u00EF", @"euml": @"\u00EB",
                  @"Eacute": @"\u00C9", @"oelig": @"\u0153"};
    }
    NSString *cur = s;
    for (int pass = 0; pass < 2; pass++) {   // 2 passes : gere aussi le double encodage (&amp;#039;)
        if ([cur rangeOfString:@"&"].location == NSNotFound) break;
        NSMutableString *out = [NSMutableString string];
        NSUInteger i = 0, n = cur.length;
        while (i < n) {
            unichar ch = [cur characterAtIndex:i];
            if (ch != '&') { [out appendFormat:@"%C", ch]; i++; continue; }
            NSRange semi = [cur rangeOfString:@";" options:0 range:NSMakeRange(i, MIN((NSUInteger)12, n - i))];
            if (semi.location == NSNotFound) { [out appendString:@"&"]; i++; continue; }
            NSString *ent = [cur substringWithRange:NSMakeRange(i + 1, semi.location - i - 1)];
            NSString *rep = nil;
            if ([ent hasPrefix:@"#"] && ent.length > 1) {
                unsigned int code = 0;
                BOOL hex = ([ent hasPrefix:@"#x"] || [ent hasPrefix:@"#X"]);
                NSScanner *sc = [NSScanner scannerWithString:[ent substringFromIndex:hex ? 2 : 1]];
                BOOL ok = hex ? [sc scanHexInt:&code] : [sc scanInt:(int *)&code];
                if (ok && code > 0 && code < 0x10FFFF) {
                    UTF32Char u = code;
                    rep = [[NSString alloc] initWithBytes:&u length:4 encoding:NSUTF32LittleEndianStringEncoding];
                }
            } else if ([ent isEqualToString:@"amp"]) {
                rep = @"&";
            } else {
                rep = named[ent];
            }
            if (rep) { [out appendString:rep]; i = semi.location + 1; }
            else { [out appendString:@"&"]; i++; }
        }
        cur = out;
    }
    return cur;
}

static NSString *MWInfoBody(NSString *t, NSString **head) {
    NSLocale *loc = [NSLocale currentLocale];
    NSMutableString *out = [NSMutableString string];
    if ([t isEqualToString:@"calendrier"]) {
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        f.locale = loc;
        f.dateFormat = @"EEEE d";
        *head = [[f stringFromDate:[NSDate date]] uppercaseStringWithLocale:loc];
        double now = [NSDate timeIntervalSinceReferenceDate];
        NSString *db = @"/var/mobile/Library/Calendar/Calendar.sqlitedb";
        NSArray *rows = MWSQL(db, [NSString stringWithFormat:@"SELECT ci.summary, oc.occurrence_start_date, ci.all_day FROM OccurrenceCache oc JOIN CalendarItem ci ON ci.ROWID = oc.event_id WHERE oc.occurrence_end_date >= %.0f ORDER BY oc.occurrence_start_date LIMIT 3", now], 3);
        if (!rows) rows = MWSQL(db, [NSString stringWithFormat:@"SELECT summary, start_date, all_day FROM CalendarItem WHERE entity_type = 2 AND end_date >= %.0f ORDER BY start_date LIMIT 3", now], 3);
        if (!rows) return nil;
        if (!rows.count) return MWL(@"Aucun événement à venir");
        NSDateFormatter *hf = [[NSDateFormatter alloc] init];
        hf.locale = loc;
        hf.dateFormat = @"HH:mm";
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.locale = loc;
        df.dateFormat = @"EEE d";
        for (NSArray *r in rows) {
            NSDate *d = [NSDate dateWithTimeIntervalSinceReferenceDate:([r[1] isKindOfClass:[NSNumber class]] ? [r[1] doubleValue] : now)];
            BOOL allday = ([r[2] isKindOfClass:[NSNumber class]] && [r[2] intValue] != 0);
            NSString *when = allday ? MWL(@"Journée") : ([[NSCalendar currentCalendar] isDateInToday:d] ? [hf stringFromDate:d] : [df stringFromDate:d]);
            [out appendFormat:@"%@  %@\n", when, MWStr(r[0])];
        }
        return out;
    }
    if ([t isEqualToString:@"rappels"]) {
        *head = MWL(@"Rappels");
        NSString *db = @"/var/mobile/Library/Calendar/Calendar.sqlitedb";
        NSArray *rows = MWSQL(db, @"SELECT summary FROM CalendarItem WHERE entity_type = 3 AND completion_date IS NULL ORDER BY (due_date IS NULL), due_date LIMIT 5", 1);
        if (!rows) rows = MWSQL(db, @"SELECT summary FROM CalendarItem WHERE entity_type = 3 AND completion_date IS NULL LIMIT 5", 1);
        if (!rows) return nil;
        if (!rows.count) return MWL(@"Rien à faire aujourd'hui");
        for (NSArray *r in rows) [out appendFormat:@"\u25CB  %@\n", MWStr(r[0])];
        return out;
    }
    if ([t isEqualToString:@"notes"]) {
        *head = MWL(@"Notes");
        NSString *db = @"/var/mobile/Library/Notes/notes.sqlite";
        NSArray *rows = MWSQL(db, @"SELECT ZTITLE FROM ZNOTE WHERE ZMARKEDFORDELETION = 0 OR ZMARKEDFORDELETION IS NULL ORDER BY ZMODIFICATIONDATE DESC LIMIT 4", 1);
        if (!rows) rows = MWSQL(db, @"SELECT ZTITLE FROM ZNOTE ORDER BY ZMODIFICATIONDATE DESC LIMIT 4", 1);
        if (!rows) return nil;
        if (!rows.count) return MWL(@"Aucune note");
        for (NSArray *r in rows) { NSString *x = MWStr(r[0]); [out appendFormat:@"%@\n", x.length ? x : MWL(@"(sans titre)")]; }
        return out;
    }
    if ([t isEqualToString:@"actus"]) {
        *head = MWL(@"Actualités");
        NSString *xml = MWHTTP(@"https://www.francetvinfo.fr/titres.rss");
        if (!xml) return nil;
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<item>.*?<title>(.*?)</title>" options:(NSRegularExpressionDotMatchesLineSeparators) error:nil];
        NSArray *ms = [re matchesInString:xml options:0 range:NSMakeRange(0, xml.length)];
        for (NSUInteger i = 0; i < ms.count && i < 3; i++) {
            NSString *ti = [xml substringWithRange:[ms[i] rangeAtIndex:1]];
            ti = [ti stringByReplacingOccurrencesOfString:@"<![CDATA[" withString:@""];
            ti = [ti stringByReplacingOccurrencesOfString:@"]]>" withString:@""];
            ti = MWUnescapeHTML(ti);
            [out appendFormat:@"\u2022 %@\n", [ti stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
        }
        return out.length ? out : nil;
    }
    return nil;
}

static NSArray *MWAllTypes(void) {
    NSMutableArray *a = [NSMutableArray arrayWithArray:@[@"meteo", @"previsions", @"musique", @"horlogeana", @"horlogemonde", @"controles", @"wifi", @"luminosite", @"date", @"mois", @"photo", @"batterie", @"stockage", @"memoire", @"lune", @"decompte", @"calendrier", @"rappels", @"notes", @"actus"]];
    return a;
}

static NSString *MWTypeTitle(NSString *t) {
    if ([t hasPrefix:@"app:"]) return MWAppName([t substringFromIndex:4]);
    NSDictionary *emo = @{@"meteo": @"☁️", @"previsions": @"📆", @"musique": @"🎵", @"horloge": @"🕐", @"horlogeana": @"🕰", @"date": @"📅", @"mois": @"🗓",
                          @"photo": @"🖼", @"batterie": @"🔋", @"stockage": @"💾", @"memoire": @"🧠", @"lune": @"🌙", @"decompte": @"🎆", @"calendrier": @"🗂", @"rappels": @"✅", @"notes": @"📝", @"actus": @"📰", @"wifi": @"📶", @"luminosite": @"☀️", @"controles": @"🎛", @"horlogemonde": @"🌍"};
    NSDictionary *nom = @{@"meteo": @"Météo", @"previsions": @"Prévisions", @"musique": @"Musique", @"horloge": @"Horloge", @"horlogeana": @"Horloge", @"date": @"Date", @"mois": @"Mois",
                          @"photo": @"Photo", @"batterie": @"Batterie", @"stockage": @"Stockage", @"memoire": @"Mémoire (RAM)", @"lune": @"Lune", @"decompte": @"Nouvel An", @"calendrier": @"Calendrier", @"rappels": @"Rappels", @"notes": @"Notes", @"actus": @"Actualités", @"wifi": @"Wi-Fi", @"luminosite": @"Luminosité", @"controles": @"Contrôles", @"horlogemonde": @"Horloge mondiale"};
    if (!nom[t]) return t;
    return [NSString stringWithFormat:@"%@  %@", emo[t], MWL(nom[t])];
}

static id MWAt(id arr, NSUInteger i) {
    return ([arr isKindOfClass:[NSArray class]] && i < [(NSArray *)arr count]) ? [(NSArray *)arr objectAtIndex:i] : nil;
}

static NSNumber *MWNum(id x) {
    if ([x isKindOfClass:[NSNumber class]]) return x;
    if ([x isKindOfClass:[NSString class]]) return @([(NSString *)x doubleValue]);
    return nil;
}

// ---------- codes meteo -> emoji + texte ----------
static NSString *MWEmoji(int code, BOOL day) {
    if (code == 0) return day ? @"☀️" : @"🌙";
    if (code == 1) return day ? @"🌤" : @"🌙";
    if (code == 2) return @"⛅️";
    if (code == 3) return @"☁️";
    if (code == 45 || code == 48) return @"🌫";
    if (code >= 51 && code <= 57) return @"🌦";
    if (code >= 61 && code <= 67) return @"🌧";
    if (code >= 71 && code <= 77) return @"❄️";
    if (code >= 80 && code <= 82) return @"🌧";
    if (code == 85 || code == 86) return @"❄️";
    if (code >= 95) return @"⛈";
    return @"🌡";
}

static NSString *MWText(int code) {
    NSString *k = @"Météo";
    if (code == 0) k = @"Ciel dégagé";
    else if (code == 1) k = @"Plutôt dégagé";
    else if (code == 2) k = @"Peu nuageux";
    else if (code == 3) k = @"Couvert";
    else if (code == 45 || code == 48) k = @"Brouillard";
    else if (code >= 51 && code <= 57) k = @"Bruine";
    else if (code >= 61 && code <= 67) k = @"Pluie";
    else if (code >= 71 && code <= 77) k = @"Neige";
    else if (code >= 80 && code <= 82) k = @"Averses";
    else if (code == 85 || code == 86) k = @"Averses de neige";
    else if (code >= 95) k = @"Orage";
    return MWL(k);
}

static int MWCodeFromEnglish(NSString *d) {
    NSString *l = [d lowercaseString];
    if ([l rangeOfString:@"thunder"].location != NSNotFound) return 95;
    if ([l rangeOfString:@"snow"].location != NSNotFound) return 71;
    if ([l rangeOfString:@"shower"].location != NSNotFound) return 80;
    if ([l rangeOfString:@"drizzle"].location != NSNotFound) return 51;
    if ([l rangeOfString:@"rain"].location != NSNotFound) return 61;
    if ([l rangeOfString:@"fog"].location != NSNotFound || [l rangeOfString:@"mist"].location != NSNotFound) return 45;
    if ([l rangeOfString:@"overcast"].location != NSNotFound || [l rangeOfString:@"cloudy"].location != NSNotFound) {
        return [l rangeOfString:@"partly"].location != NSNotFound ? 2 : 3;
    }
    if ([l rangeOfString:@"clear"].location != NSNotFound || [l rangeOfString:@"sunny"].location != NSNotFound) return 0;
    return 2;
}

// ---------- lecture de la reponse (Open-Meteo ou wttr.in) ----------
static NSString *MWShortDay(NSString *iso) {
    NSDateFormatter *pf = [[NSDateFormatter alloc] init];
    pf.dateFormat = @"yyyy-MM-dd";
    pf.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    NSDate *d = [pf dateFromString:iso];
    if (!d) return @"?";
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"EEE";
    df.locale = [NSLocale currentLocale];
    return [[df stringFromDate:d] stringByReplacingOccurrencesOfString:@"." withString:@""];
}

static NSDictionary *MWParse(NSData *data) {
    @try {
        id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]]) return nil;
        NSDictionary *root = j;
        NSMutableDictionary *out = [NSMutableDictionary dictionary];

        NSDictionary *cw = root[@"current_weather"];
        if ([cw isKindOfClass:[NSDictionary class]] && MWNum(cw[@"temperature"])) {
            out[@"temp"] = MWNum(cw[@"temperature"]);
            out[@"code"] = MWNum(cw[@"weathercode"]) ?: @0;
            out[@"day"] = MWNum(cw[@"is_day"]) ?: @1;
            NSDictionary *daily = root[@"daily"];
            if ([daily isKindOfClass:[NSDictionary class]]) {
                NSArray *times = daily[@"time"];
                NSArray *codes = daily[@"weathercode"];
                NSArray *mx = daily[@"temperature_2m_max"];
                NSArray *mn = daily[@"temperature_2m_min"];
                if (MWNum(MWAt(mx, 0))) out[@"max"] = MWNum(MWAt(mx, 0));
                if (MWNum(MWAt(mn, 0))) out[@"min"] = MWNum(MWAt(mn, 0));
                NSMutableArray *days = [NSMutableArray array];
                for (NSUInteger i = 0; i < 5; i++) {
                    NSString *t = MWAt(times, i);
                    NSNumber *a = MWNum(MWAt(mx, i)), *b = MWNum(MWAt(mn, i));
                    if (![t isKindOfClass:[NSString class]] || !a || !b) break;
                    [days addObject:@{@"d": MWShortDay(t), @"c": MWNum(MWAt(codes, i)) ?: @0, @"mx": a, @"mn": b}];
                }
                if (days.count) out[@"days"] = days;
            }
            return out;
        }

        NSArray *cc = root[@"current_condition"];
        if ([cc isKindOfClass:[NSArray class]] && cc.count && [cc[0] isKindOfClass:[NSDictionary class]]) {
            NSDictionary *c = cc[0];
            if (!MWNum(c[@"temp_C"])) return nil;
            out[@"temp"] = MWNum(c[@"temp_C"]);
            NSArray *wd = c[@"weatherDesc"];
            NSString *desc = @"";
            if ([wd isKindOfClass:[NSArray class]] && wd.count && [wd[0] isKindOfClass:[NSDictionary class]]) desc = wd[0][@"value"] ?: @"";
            out[@"code"] = @(MWCodeFromEnglish(desc));
            NSInteger hr = [[NSCalendar currentCalendar] component:NSCalendarUnitHour fromDate:[NSDate date]];
            out[@"day"] = @((hr >= 6 && hr < 19) ? 1 : 0);
            NSArray *w = root[@"weather"];
            if ([w isKindOfClass:[NSArray class]] && w.count && [w[0] isKindOfClass:[NSDictionary class]]) {
                if (MWNum(w[0][@"maxtempC"])) out[@"max"] = MWNum(w[0][@"maxtempC"]);
                if (MWNum(w[0][@"mintempC"])) out[@"min"] = MWNum(w[0][@"mintempC"]);
                NSMutableArray *days = [NSMutableArray array];
                for (NSUInteger i = 0; i < 5 && i < w.count; i++) {
                    NSDictionary *wi = w[i];
                    if (![wi isKindOfClass:[NSDictionary class]]) break;
                    NSString *dt = wi[@"date"];
                    NSNumber *a = MWNum(wi[@"maxtempC"]), *b = MWNum(wi[@"mintempC"]);
                    if (![dt isKindOfClass:[NSString class]] || !a || !b) break;
                    NSString *dsc = @"";
                    id hrl = MWAt(wi[@"hourly"], 4);
                    if ([hrl isKindOfClass:[NSDictionary class]]) {
                        id wdd = MWAt(hrl[@"weatherDesc"], 0);
                        if ([wdd isKindOfClass:[NSDictionary class]]) dsc = wdd[@"value"] ?: @"";
                    }
                    [days addObject:@{@"d": MWShortDay(dt), @"c": @(MWCodeFromEnglish(dsc)), @"mx": a, @"mn": b}];
                }
                if (days.count) out[@"days"] = days;
            }
            return out;
        }
    } @catch (...) {}
    return nil;
}

// ---------- infos systeme (memoire) ----------
static uint64_t MWFreeRAM(void) {
    vm_statistics_data_t vm;
    mach_msg_type_number_t cnt = HOST_VM_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_VM_INFO, (host_info_t)&vm, &cnt) != KERN_SUCCESS) return 0;
    uint64_t page = (uint64_t)sysconf(_SC_PAGESIZE);
    return ((uint64_t)vm.free_count + (uint64_t)vm.inactive_count) * page;
}

// ---------- images ----------
// miniature via ImageIO : pas de decodage complet de la photo (leger pour l'iPad 2) et orientation EXIF geree.
// les fonctions sont trouvees avec dlsym : aucun framework a ajouter au Makefile.
static UIImage *MWImageIOThumb(NSString *path, CGFloat maxDim) {
    static CGImageSourceRef (*createSrc)(CFURLRef, CFDictionaryRef) = NULL;
    static CGImageRef (*createThumb)(CGImageSourceRef, size_t, CFDictionaryRef) = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        createSrc = (CGImageSourceRef (*)(CFURLRef, CFDictionaryRef))dlsym(RTLD_DEFAULT, "CGImageSourceCreateWithURL");
        createThumb = (CGImageRef (*)(CGImageSourceRef, size_t, CFDictionaryRef))dlsym(RTLD_DEFAULT, "CGImageSourceCreateThumbnailAtIndex");
    });
    if (!createSrc || !createThumb || !path.length) return nil;
    CGImageSourceRef src = createSrc((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return nil;
    NSDictionary *opt = @{@"kCGImageSourceCreateThumbnailFromImageAlways": @YES,
                          @"kCGImageSourceCreateThumbnailWithTransform": @YES,
                          @"kCGImageSourceShouldCache": @NO,
                          @"kCGImageSourceThumbnailMaxPixelSize": @(maxDim)};
    CGImageRef cg = createThumb(src, 0, (__bridge CFDictionaryRef)opt);
    CFRelease(src);
    if (!cg) return nil;
    UIImage *im = [UIImage imageWithCGImage:cg scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    return im;
}

// vrai si l'image est (presque) entierement noire ou transparente : on la considere comme illisible
static double MWImageLum(UIImage *im) {
    CGImageRef cg = im.CGImage;
    if (!cg) return 0.0;
    uint8_t buf[16 * 16 * 4];
    memset(buf, 0, sizeof(buf));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(buf, 16, 16, 8, 64, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return 255.0;
    CGContextDrawImage(c, CGRectMake(0, 0, 16, 16), cg);
    CGContextRelease(c);
    unsigned long sum = 0;
    for (int i = 0; i < 16 * 16; i++) sum += buf[i * 4] + buf[i * 4 + 1] + buf[i * 4 + 2];
    return sum / (16.0 * 16.0 * 3.0);
}

static BOOL MWImageIsBlack(UIImage *im) { return MWImageLum(im) < 3.0; }

static UIImage *MWLoadScaled(NSString *path, CGFloat maxDim) {
    UIImage *t = MWImageIOThumb(path, maxDim);
    if (t && t.size.width > 0 && t.size.height > 0) {
        if (!MWImageIsBlack(t)) return t;
        MWLog([NSString stringWithFormat:@"miniature noire (ImageIO): %@", path]);
    }
    // secours : chargement UIKit classique
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    UIImage *im = data.length ? [UIImage imageWithData:data] : [UIImage imageWithContentsOfFile:path];
    if (!im || im.size.width <= 0 || im.size.height <= 0) {
        MWLog([NSString stringWithFormat:@"photo illisible: %@", path]);
        return nil;
    }
    CGFloat m = MAX(im.size.width, im.size.height);
    if (m <= maxDim) return MWImageIsBlack(im) ? nil : im;
    CGFloat sc = maxDim / m;
    CGSize ns = CGSizeMake(floor(im.size.width * sc), floor(im.size.height * sc));
    UIGraphicsBeginImageContextWithOptions(ns, NO, 1.0);   // NO : si le dessin echoue, on n'obtient pas un carre noir
    [im drawInRect:CGRectMake(0, 0, ns.width, ns.height)];
    UIImage *o = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (o && MWImageIsBlack(o)) { MWLog([NSString stringWithFormat:@"photo noire apres dessin: %@", path]); return nil; }
    return o;
}

static UIImage *MWSquareThumb(UIImage *im, CGFloat side) {
    if (!im || im.size.width <= 0 || im.size.height <= 0) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(side, side), NO, 1.0);
    CGFloat s = MAX(side / im.size.width, side / im.size.height);
    CGFloat w = im.size.width * s, h = im.size.height * s;
    [im drawInRect:CGRectMake((side - w) / 2.0, (side - h) / 2.0, w, h)];
    UIImage *o = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return o;
}

// icones vectorielles des boutons de musique : 0 precedent, 1 lecture, 2 pause, 3 suivant
static UIImage *MWGlyph(int kind) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(64, 64), NO, 0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    if (kind == 1 || kind == 2) {
        [[UIColor whiteColor] setFill];
        CGContextFillEllipseInRect(c, CGRectMake(2, 2, 60, 60));
        [[UIColor colorWithWhite:0.1 alpha:1.0] setFill];
        if (kind == 1) {
            UIBezierPath *t = [UIBezierPath bezierPath];
            [t moveToPoint:CGPointMake(25, 18)]; [t addLineToPoint:CGPointMake(25, 46)]; [t addLineToPoint:CGPointMake(48, 32)]; [t closePath];
            [t fill];
        } else {
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(22, 19, 8, 26) cornerRadius:2.5] fill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(34, 19, 8, 26) cornerRadius:2.5] fill];
        }
    } else {
        [[UIColor colorWithWhite:1.0 alpha:0.95] setFill];
        UIBezierPath *t = [UIBezierPath bezierPath];
        if (kind == 0) {
            [t moveToPoint:CGPointMake(48, 16)]; [t addLineToPoint:CGPointMake(48, 48)]; [t addLineToPoint:CGPointMake(22, 32)]; [t closePath];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(14, 16, 6, 32) cornerRadius:2.5] fill];
        } else {
            [t moveToPoint:CGPointMake(16, 16)]; [t addLineToPoint:CGPointMake(16, 48)]; [t addLineToPoint:CGPointMake(42, 32)]; [t closePath];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(44, 16, 6, 32) cornerRadius:2.5] fill];
        }
        [t fill];
    }
    UIImage *im = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return im;
}

// ---------- musique (MediaRemote, charge a l'execution) ----------
static void (*gMRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *)) = NULL;
static void (*gMRSend)(int, id) = NULL;

static void MWLoadMR(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!h) { MWLog(@"MediaRemote introuvable"); return; }
    *(void **)(&gMRGetInfo) = dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    *(void **)(&gMRSend) = dlsym(h, "MRMediaRemoteSendCommand");
    MWLog([NSString stringWithFormat:@"MediaRemote: info=%d commande=%d", gMRGetInfo != NULL, gMRSend != NULL]);
}

// ---------- classes ----------
static UIColor *MWRGB(CGFloat r, CGFloat g, CGFloat b) { return [UIColor colorWithRed:r green:g blue:b alpha:1.0]; }

// ---------- couleurs des widgets (0 = couleur d'origine, 1 a 10 = palette) ----------
static const NSInteger kMWTintCount = 10;
static BOOL MWTintColors(NSInteger idx, UIColor **a, UIColor **b, BOOL *lightBg) {
    static const CGFloat P[10][3] = {
        {0.20, 0.48, 0.96}, {0.55, 0.36, 0.90}, {0.92, 0.30, 0.55}, {0.92, 0.25, 0.22}, {0.97, 0.55, 0.15},
        {0.98, 0.80, 0.20}, {0.20, 0.72, 0.40}, {0.15, 0.70, 0.72}, {0.42, 0.42, 0.45}, {0.10, 0.10, 0.11}};
    if (idx < 1 || idx > kMWTintCount) return NO;
    const CGFloat *c = P[idx - 1];
    if (a) *a = MWRGB(MIN(1.0, c[0] + 0.10), MIN(1.0, c[1] + 0.10), MIN(1.0, c[2] + 0.10));
    if (b) *b = MWRGB(c[0] * 0.78, c[1] * 0.78, c[2] * 0.78);
    if (lightBg) *lightBg = (idx == 6);   // jaune : texte fonce
    return YES;
}

// Compatible iOS 8.0 -> 9 : systemFontOfSize:weight: n'existe qu'a partir d'iOS 8.2
static UIFont *MWSysFont(CGFloat size, CGFloat weight) {
    if ([UIFont respondsToSelector:@selector(systemFontOfSize:weight:)]) return [UIFont systemFontOfSize:size weight:weight];
    return weight >= 0.3 ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
}

// Appareils Bluetooth connectes qui donnent leur batterie (casque, montre...) : API privee, tout est protege.
// Si l'API n'existe pas sur cette version d'iOS, la liste est vide et le widget montre seulement l'appareil lui-meme.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
#pragma clang diagnostic ignored "-Wundeclared-selector"
static NSArray *MWBTDevices(void) {
    NSMutableArray *out = [NSMutableArray array];
    @try {
        static BOOL loaded = NO;
        if (!loaded) { loaded = YES; dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY); }
        Class bm = NSClassFromString(@"BluetoothManager");
        if (!bm || ![bm respondsToSelector:@selector(sharedInstance)]) return out;
        id mgr = [bm performSelector:@selector(sharedInstance)];
        if (!mgr || ![mgr respondsToSelector:@selector(connectedDevices)]) return out;
        for (id d in [mgr performSelector:@selector(connectedDevices)]) {
            @try {
                id lvv = [d valueForKey:@"batteryLevel"];
                int lv = [lvv respondsToSelector:@selector(intValue)] ? [lvv intValue] : 0;
                if (lv <= 0 || lv > 100) continue;
                id nm = [d respondsToSelector:@selector(name)] ? [d performSelector:@selector(name)] : nil;
                [out addObject:@{@"name": ([nm isKindOfClass:[NSString class]] ? nm : @""), @"level": @(lv)}];
            } @catch (...) {}
        }
    } @catch (...) {}
    return out;
}
#pragma clang diagnostic pop

// ---------- widgets cliquables (facon iPadOS 18) : Wi-Fi, Luminosite, Controles, Horloge mondiale ----------
static BOOL MWIsClickType(NSString *t) {
    return [@[@"wifi", @"luminosite", @"controles", @"horlogemonde"] containsObject:t];
}

static id MWShared(const char *cls) {
    Class c = objc_getClass(cls);
    if (!c || ![c respondsToSelector:@selector(sharedInstance)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)c, @selector(sharedInstance));
}
static BOOL MWCallBool(id o, SEL s) {
    if (!o || ![o respondsToSelector:s]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(o, s);
}
static void MWCallSetBool(id o, SEL s, BOOL v) {
    if (!o || ![o respondsToSelector:s]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(o, s, v);
}
static void MWCallVoid(id o, SEL s) {
    if (!o || ![o respondsToSelector:s]) return;
    ((void (*)(id, SEL))objc_msgSend)(o, s);
}

static id MWBluetoothMgr(void) {
    static BOOL loaded = NO;
    if (!loaded) { loaded = YES; dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY); }
    return MWShared("BluetoothManager");
}

static id MWRadios(void) {
    static id r = nil;
    if (!r) {
        dlopen("/System/Library/PrivateFrameworks/AppSupport.framework/AppSupport", RTLD_LAZY);
        Class c = objc_getClass("RadiosPreferences");
        if (c) r = [[(id)c alloc] init];
    }
    return r;
}

static NSMutableDictionary *gClickOver = nil;   // etat choisi tout juste (le systeme met un instant a suivre)

static BOOL MWToggleGet(NSString *key) {
    NSDictionary *o = gClickOver[key];
    if (o && [[NSDate date] timeIntervalSinceDate:o[@"t"]] < 2.0) return [o[@"v"] boolValue];
    @try {
        if ([key isEqualToString:@"wifi"]) return MWCallBool(MWShared("SBWiFiManager"), @selector(wiFiEnabled));
        if ([key isEqualToString:@"bt"]) {
            id m = MWBluetoothMgr();
            return MWCallBool(m, @selector(powered)) || MWCallBool(m, @selector(enabled));
        }
        if ([key isEqualToString:@"rot"]) return MWCallBool(MWShared("SBOrientationLockManager"), @selector(isUserLocked));
        if ([key isEqualToString:@"avion"]) return MWCallBool(MWRadios(), @selector(airplaneMode));
    } @catch (...) {}
    return NO;
}

static void MWToggleSet(NSString *key, BOOL on) {
    if (!gClickOver) gClickOver = [NSMutableDictionary dictionary];
    gClickOver[key] = @{@"v": @(on), @"t": [NSDate date]};
    @try {
        if ([key isEqualToString:@"wifi"]) MWCallSetBool(MWShared("SBWiFiManager"), @selector(setWiFiEnabled:), on);
        else if ([key isEqualToString:@"bt"]) {
            id m = MWBluetoothMgr();
            MWCallSetBool(m, @selector(setPowered:), on);
            MWCallSetBool(m, @selector(setEnabled:), on);
        } else if ([key isEqualToString:@"rot"]) {
            MWCallVoid(MWShared("SBOrientationLockManager"), on ? @selector(lock) : @selector(unlock));
        } else if ([key isEqualToString:@"avion"]) {
            id r = MWRadios();
            MWCallSetBool(r, @selector(setAirplaneMode:), on);
            MWCallVoid(r, @selector(synchronize));
        }
    } @catch (NSException *e) {}
    MWLog([NSString stringWithFormat:@"bouton %@ -> %d", key, (int)on]);
}

// villes de l'horloge mondiale : la 1re est l'heure de l'iPad
static NSArray *MWWorldZones(void) {
    static NSArray *z = nil;
    if (!z) {
        NSTimeZone *gmt = [NSTimeZone timeZoneForSecondsFromGMT:0];
        z = @[@{@"n": @"", @"tz": [NSTimeZone localTimeZone] ?: gmt},
              @{@"n": @"Paris", @"tz": [NSTimeZone timeZoneWithName:@"Europe/Paris"] ?: gmt},
              @{@"n": @"New York", @"tz": [NSTimeZone timeZoneWithName:@"America/New_York"] ?: gmt},
              @{@"n": @"Tokyo", @"tz": [NSTimeZone timeZoneWithName:@"Asia/Tokyo"] ?: gmt}];
    }
    return z;
}

// texte dessine (CATextLayer) : centre ou aligne a gauche
static CATextLayer *MWBatText(NSString *str, CGFloat size, BOOL bold, CGRect f, BOOL left, UIColor *col) {
    CATextLayer *t = [CATextLayer layer];
    t.string = str;
    t.font = (__bridge CFTypeRef)(bold ? @"HelveticaNeue-Medium" : @"HelveticaNeue");
    t.fontSize = size;
    t.alignmentMode = left ? kCAAlignmentLeft : kCAAlignmentCenter;
    t.foregroundColor = col.CGColor;
    t.contentsScale = [UIScreen mainScreen].scale;
    t.frame = f;
    return t;
}

@interface MWPage : NSObject
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, weak) UIView *host;
@property (nonatomic, strong) NSMutableArray *widgets;
@property (nonatomic, strong) UIButton *plusButton;
@property (nonatomic, assign) NSUInteger sig;      // signature de la grille (taille + widgets) a la derniere remise en place des icones
@property (nonatomic, assign) NSUInteger fitKey;   // signature pour laquelle "fit" est valable
@property (nonatomic, strong) NSMutableDictionary *fit;   // widget -> cases reellement occupees dans la grille actuelle (portrait / paysage)
@end

@implementation MWPage
@end

@interface MWWidgetView : UIView
@property (nonatomic, copy) NSString *type;
@property (nonatomic, weak) MWPage *page;
@property (nonatomic, assign) NSInteger col;
@property (nonatomic, assign) NSInteger row;
@property (nonatomic, assign) NSInteger up;         // places gagnees vers le haut (0 a 2)
@property (nonatomic, assign) NSInteger down;
@property (nonatomic, assign) NSInteger left;
@property (nonatomic, assign) NSInteger right;
@property (nonatomic, assign) BOOL curLand;           // la mise en page active (col/row/up/down/left/right) est celle du paysage
@property (nonatomic, strong) NSDictionary *layP;     // mise en page portrait memorisee
@property (nonatomic, strong) NSDictionary *layL;     // mise en page paysage memorisee
@property (nonatomic, assign) NSInteger i0up;       // tailles au debut d'un geste d'agrandissement
@property (nonatomic, assign) NSInteger i0down;
@property (nonatomic, assign) NSInteger i0left;
@property (nonatomic, assign) NSInteger i0right;
@property (nonatomic, assign) CGPoint dragStart;
@property (nonatomic, assign) CGFloat curScale;
@property (nonatomic, assign) NSUInteger artSig;
@property (nonatomic, strong) UILabel *cityLabel;
@property (nonatomic, strong) UILabel *tempLabel;
@property (nonatomic, strong) UILabel *iconLabel;
@property (nonatomic, strong) UILabel *condLabel;
@property (nonatomic, strong) UILabel *hiloLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *bodyLabel;
@property (nonatomic, strong) UIImageView *artView;
@property (nonatomic, strong) UIImageView *photoView;
@property (nonatomic, copy) NSString *photoPath;
@property (nonatomic, weak) UIView *dragSup;
@property (nonatomic, strong) UIButton *prevBtn;
@property (nonatomic, strong) UIButton *playBtn;
@property (nonatomic, strong) UIButton *nextBtn;
@property (nonatomic, strong) CAGradientLayer *grad;
@property (nonatomic, strong) UIButton *delButton;
@property (nonatomic, strong) UIButton *colorButton;
@property (nonatomic, assign) NSInteger tintIndex;   // 0 = couleur d'origine
@property (nonatomic, strong) UIColor *natA;
@property (nonatomic, strong) UIColor *natB;
@property (nonatomic, strong) NSArray *natText;
@property (nonatomic, strong) UIView *handleBR;
@property (nonatomic, strong) UIView *handleTL;
@property (nonatomic, strong) CAShapeLayer *ringTrack;
@property (nonatomic, strong) CAShapeLayer *ringProgress;
@property (nonatomic, strong) NSArray *tracked;        // vues du contenu (mises a l'echelle avec le widget)
@property (nonatomic, strong) NSArray *baseFrames;
@property (nonatomic, strong) NSArray *baseSizes;
@property (nonatomic, strong) NSArray *clickViews;
@property (nonatomic, strong) NSArray *batDevs;       // appareils du widget Batterie
@property (nonatomic, assign) CGSize batSize;         // taille pour laquelle le dessin est fait     // vues propres aux widgets cliquables
- (void)buildClick:(NSString *)type;
- (void)layoutClick;
- (void)refreshClick;
- (void)drawBattery;
- (instancetype)initWithType:(NSString *)type col:(NSInteger)col row:(NSInteger)row up:(NSInteger)up down:(NSInteger)down left:(NSInteger)left right:(NSInteger)right;
- (void)applyInfo:(NSDictionary *)info stale:(BOOL)stale;
- (void)showStatus:(NSString *)s;
- (void)refresh;
- (void)applyPhoto;
- (void)prime;
- (void)setEditing:(BOOL)e;
- (void)applyTint:(NSInteger)idx;
- (void)switchLandscape:(BOOL)land;
@end

static void MWFetch(NSUInteger idx, NSString *lastErr);

@interface MWManager : NSObject <UIGestureRecognizerDelegate, UIScrollViewDelegate>
- (void)widgetLongPress:(UILongPressGestureRecognizer *)g;
- (void)widgetTap:(UITapGestureRecognizer *)g;
- (void)widgetPan:(UIPanGestureRecognizer *)g;
- (void)handlePan:(UIPanGestureRecognizer *)g;
- (void)deleteTapped:(UIButton *)b;
- (void)plusTapped:(UIButton *)b;
- (void)musicTapped:(UIButton *)b;
- (void)pickTapped:(UIButton *)b;
- (void)typeSwitched:(UISwitch *)sw;
- (void)clickTapped:(UIButton *)b;
- (void)clickSlider:(UISlider *)sl;
- (void)pushSwitched:(UISwitch *)sw;
- (void)photoTapped:(UIButton *)b;
- (void)dismissGallery;
- (void)dismissPicker;
- (void)galleryRowTapped:(UIButton *)b;
- (void)pickBack;
- (void)pickAddTapped:(UIButton *)b;
- (void)colorTapped:(UIButton *)b;
- (void)swatchTapped:(UIButton *)b;
- (void)dismissColors;
- (void)tick:(NSTimer *)t;
- (void)musicTick:(NSTimer *)t;
- (void)fastTick:(NSTimer *)t;
- (void)battChanged;
@end

static void MWEnterEditing(void);
static void MWExitEditing(void);
static void MWDismissGallery(void);
static void MWDismissColors(void);
static void MWHeal(void);

@implementation MWWidgetView

- (UILabel *)makeLabel:(CGRect)f font:(UIFont *)font {
    UILabel *l = [[UILabel alloc] initWithFrame:f];
    l.backgroundColor = [UIColor clearColor];
    l.font = font;
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.7;
    [self addSubview:l];
    return l;
}

- (void)setGradFrom:(UIColor *)a to:(UIColor *)b {
    self.natA = a;
    self.natB = b;
    UIColor *ta = nil, *tb = nil;
    if (self.tintIndex > 0 && MWTintColors(self.tintIndex, &ta, &tb, NULL)) { a = ta; b = tb; }   // couleur choisie par l'utilisateur
    self.grad.colors = @[(id)a.CGColor, (id)b.CGColor];
}

- (void)setupRingWithColor:(UIColor *)color {
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(85, 66) radius:40 startAngle:-M_PI_2 endAngle:(3.0 * M_PI_2) clockwise:YES];
    self.ringTrack = [CAShapeLayer layer];
    self.ringTrack.bounds = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
    self.ringTrack.position = CGPointMake(kMWBaseW / 2.0, kMWBaseH / 2.0);
    self.ringTrack.path = path.CGPath;
    self.ringTrack.fillColor = [UIColor clearColor].CGColor;
    self.ringTrack.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    self.ringTrack.lineWidth = 9.0;
    [self.layer addSublayer:self.ringTrack];
    self.ringProgress = [CAShapeLayer layer];
    self.ringProgress.bounds = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
    self.ringProgress.position = CGPointMake(kMWBaseW / 2.0, kMWBaseH / 2.0);
    self.ringProgress.path = path.CGPath;
    self.ringProgress.fillColor = [UIColor clearColor].CGColor;
    self.ringProgress.strokeColor = color.CGColor;
    self.ringProgress.lineWidth = 9.0;
    self.ringProgress.lineCap = kCALineCapRound;
    self.ringProgress.strokeEnd = 0.0;
    [self.layer addSublayer:self.ringProgress];
    self.tempLabel.frame = CGRectMake(35, 48, 100, 36);
    self.tempLabel.font = MWSysFont(27, 0.23);
    self.tempLabel.textAlignment = NSTextAlignmentCenter;
    self.condLabel.frame = CGRectMake(10, 116, 150, 18);
    self.condLabel.textAlignment = NSTextAlignmentCenter;
    self.iconLabel.hidden = YES;
    self.hiloLabel.hidden = YES;
}

- (UIButton *)makeMusicButton:(int)glyph frame:(CGRect)f tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = f;
    [b setImage:MWGlyph(glyph) forState:UIControlStateNormal];
    b.imageView.contentMode = UIViewContentModeScaleAspectFit;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
    b.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
    b.adjustsImageWhenHighlighted = YES;
    b.tag = tag;
    [b addTarget:gMgr action:@selector(musicTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}

// poignee d'angle facon iOS 18 : un quart de cercle blanc
- (UIView *)makeHandle:(BOOL)bottomRight tag:(NSInteger)tag {
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    h.tag = tag;
    h.backgroundColor = [UIColor clearColor];
    CAShapeLayer *l = [CAShapeLayer layer];
    UIBezierPath *p = bottomRight
        ? [UIBezierPath bezierPathWithArcCenter:CGPointMake(14, 14) radius:20 startAngle:0 endAngle:M_PI_2 clockwise:YES]
        : [UIBezierPath bezierPathWithArcCenter:CGPointMake(30, 30) radius:20 startAngle:M_PI endAngle:(3.0 * M_PI_2) clockwise:YES];
    l.path = p.CGPath;
    l.fillColor = [UIColor clearColor].CGColor;
    l.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;
    l.lineWidth = 4.5;
    l.lineCap = kCALineCapRound;
    l.shadowColor = [UIColor blackColor].CGColor;
    l.shadowOpacity = 0.35;
    l.shadowRadius = 2.0;
    l.shadowOffset = CGSizeMake(0, 1);
    [h.layer addSublayer:l];
    UIPanGestureRecognizer *pn = [[UIPanGestureRecognizer alloc] initWithTarget:gMgr action:@selector(handlePan:)];
    pn.maximumNumberOfTouches = 1;
    [h addGestureRecognizer:pn];
    h.hidden = YES;
    [self addSubview:h];
    return h;
}

- (instancetype)initWithType:(NSString *)type col:(NSInteger)col row:(NSInteger)row up:(NSInteger)up down:(NSInteger)down left:(NSInteger)left right:(NSInteger)right {
    self = [super initWithFrame:CGRectMake(0, 0, kMWBaseW, kMWBaseH)];
    if (!self) return nil;
    self.type = type;
    self.col = col;
    self.row = row;
    self.up = MAX(0, MIN(2, up));
    self.down = MAX(0, MIN(2, down));
    self.left = MAX(0, MIN(2, left));
    self.right = MAX(0, MIN(2, right));
    self.curScale = 1.0;
    self.userInteractionEnabled = YES;
    self.layer.cornerRadius = 24.0;
    self.layer.masksToBounds = YES;

    self.grad = [CAGradientLayer layer];
    self.grad.frame = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
    self.grad.zPosition = -10;   // le fond reste toujours derriere (photo, textes...)
    [self.layer insertSublayer:self.grad atIndex:0];

    self.cityLabel = [self makeLabel:CGRectMake(14, 10, 142, 20) font:[UIFont boldSystemFontOfSize:15]];
    self.tempLabel = [self makeLabel:CGRectMake(14, 28, 100, 50) font:MWSysFont(42, -0.4)];
    self.iconLabel = [self makeLabel:CGRectMake(108, 32, 52, 44) font:[UIFont systemFontOfSize:34]];
    self.iconLabel.textAlignment = NSTextAlignmentCenter;
    self.condLabel = [self makeLabel:CGRectMake(14, 84, 142, 18) font:[UIFont boldSystemFontOfSize:13]];
    self.hiloLabel = [self makeLabel:CGRectMake(14, 102, 142, 16) font:[UIFont systemFontOfSize:12]];
    self.statusLabel = [self makeLabel:CGRectMake(14, 126, 142, 14) font:[UIFont systemFontOfSize:9]];
    self.bodyLabel = [[UILabel alloc] initWithFrame:CGRectMake(12, 32, 146, 106)];
    self.bodyLabel.backgroundColor = [UIColor clearColor];
    self.bodyLabel.numberOfLines = 0;
    self.bodyLabel.hidden = YES;
    [self addSubview:self.bodyLabel];

    UIColor *w1 = [UIColor colorWithWhite:1.0 alpha:1.0];
    UIColor *w2 = [UIColor colorWithWhite:1.0 alpha:0.9];
    UIColor *w3 = [UIColor colorWithWhite:1.0 alpha:0.7];
    NSMutableArray *extra = [NSMutableArray array];   // vues en plus a mettre a l'echelle

    if ([type hasPrefix:@"app:"]) {
        NSString *bid = [type substringFromIndex:4];
        [self setGradFrom:MWRGB(0.16, 0.16, 0.18) to:MWRGB(0.10, 0.10, 0.12)];
        self.iconLabel.hidden = YES;
        self.tempLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.cityLabel.text = MWAppName(bid);
        self.cityLabel.frame = CGRectMake(14, 92, 142, 24);
        self.cityLabel.font = MWSysFont(18, 0.3);
        self.condLabel.frame = CGRectMake(14, 116, 142, 20);
        CAShapeLayer *box = [CAShapeLayer layer];
        box.bounds = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
        box.position = CGPointMake(kMWBaseW / 2.0, kMWBaseH / 2.0);
        CALayer *ic = [CALayer layer];
        ic.name = @"icon";
        ic.frame = CGRectMake(14, 14, 66, 66);
        ic.cornerRadius = 15.0;
        ic.masksToBounds = YES;
        ic.backgroundColor = [UIColor colorWithWhite:0.25 alpha:1.0].CGColor;
        [box addSublayer:ic];
        CAShapeLayer *bd = [CAShapeLayer layer];
        bd.name = @"bdg";
        bd.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(146 - 14, 26 - 14, 28, 28)].CGPath;
        bd.fillColor = MWRGB(1.0, 0.23, 0.19).CGColor;
        bd.hidden = YES;
        [box addSublayer:bd];
        CATextLayer *bt = [CATextLayer layer];
        bt.name = @"bdgtxt";
        bt.font = (__bridge CFTypeRef)@"HelveticaNeue-Bold";
        bt.fontSize = 14;
        bt.alignmentMode = kCAAlignmentCenter;
        bt.foregroundColor = [UIColor whiteColor].CGColor;
        bt.contentsScale = [UIScreen mainScreen].scale;
        bt.frame = CGRectMake(146 - 20, 26 - 9, 40, 18);
        bt.hidden = YES;
        [box addSublayer:bt];
        self.ringTrack = box;
        [self.layer addSublayer:box];
    } else if (MWIsInfoType(type)) {
        BOOL dark = [type isEqualToString:@"actus"];
        if ([type isEqualToString:@"notes"]) [self setGradFrom:MWRGB(1.0, 0.96, 0.72) to:MWRGB(0.99, 0.90, 0.50)];
        else if (!dark) [self setGradFrom:MWRGB(0.99, 0.99, 1.0) to:MWRGB(0.95, 0.95, 0.97)];
        else [self setGradFrom:MWRGB(0.12, 0.12, 0.13) to:MWRGB(0.09, 0.09, 0.10)];
        if (!dark) {
            w1 = [UIColor colorWithWhite:0.08 alpha:1.0];
            w2 = [UIColor colorWithWhite:0.15 alpha:0.95];
            w3 = [UIColor colorWithWhite:0.3 alpha:0.7];
        }
        self.iconLabel.hidden = YES;
        self.tempLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.cityLabel.frame = CGRectMake(14, 10, 142, 22);
        self.cityLabel.font = MWSysFont(15, 0.4);
        self.cityLabel.text = MWTypeTitle(type);
        self.bodyLabel.hidden = NO;
        self.bodyLabel.frame = CGRectMake(14, 36, 144, 104);
        self.bodyLabel.font = [UIFont systemFontOfSize:13];
        self.bodyLabel.text = MWL(@"Chargement...");
    } else if ([type isEqualToString:@"horloge"]) {
        // proposition 1 : horloge numerique, graduations autour d'un carre arrondi
        [self setGradFrom:MWRGB(0.97, 0.97, 0.98) to:MWRGB(0.93, 0.93, 0.95)];
        w1 = [UIColor colorWithWhite:0.08 alpha:1.0];
        w2 = [UIColor colorWithWhite:0.15 alpha:0.9];
        w3 = [UIColor colorWithWhite:0.3 alpha:0.7];
        self.cityLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        CAShapeLayer *tk = [CAShapeLayer layer];
        tk.bounds = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
        tk.position = CGPointMake(kMWBaseW / 2.0, kMWBaseH / 2.0);
        tk.path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(16, 14, 138, 120) cornerRadius:30].CGPath;
        tk.fillColor = [UIColor clearColor].CGColor;
        tk.strokeColor = [UIColor colorWithWhite:0.35 alpha:0.75].CGColor;
        tk.lineWidth = 6.0;
        tk.lineDashPattern = @[@1.4, @4.1];
        self.ringTrack = tk;
        [self.layer addSublayer:tk];
        self.tempLabel.frame = CGRectMake(20, 38, 130, 72);
        self.tempLabel.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:60] ?: MWSysFont(54, 0.4);
        self.tempLabel.textAlignment = NSTextAlignmentCenter;
        self.tempLabel.adjustsFontSizeToFitWidth = YES;
        self.tempLabel.minimumScaleFactor = 0.6;
    } else if ([type isEqualToString:@"horlogeana"]) {
        // horloge facon iOS : le cadran remplit le widget, graduations, 12-3-6-9, aiguilles epaisses effilees pres du centre, trotteuse orange
        [self setGradFrom:MWRGB(0.98, 0.98, 0.99) to:MWRGB(0.93, 0.93, 0.95)];
        self.cityLabel.hidden = YES;
        self.tempLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        UIColor *ink = [UIColor colorWithWhite:0.1 alpha:1.0];
        CAShapeLayer *face = [CAShapeLayer layer];
        face.bounds = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
        face.position = CGPointMake(kMWBaseW / 2.0, kMWBaseH / 2.0);
        face.fillColor = [UIColor clearColor].CGColor;
        // graduations : 60 petits traits, plus gros toutes les 5 minutes (sauf aux places des chiffres 12-3-6-9)
        UIBezierPath *minTicks = [UIBezierPath bezierPath];
        UIBezierPath *hourTicks = [UIBezierPath bezierPath];
        for (int i = 0; i < 60; i++) {
            double a = i * M_PI / 30.0;
            BOOL isHour = (i % 5 == 0);
            if (i % 15 == 0) continue;
            double r0 = isHour ? 56.0 : 61.0, r1 = 66.0;
            UIBezierPath *p = isHour ? hourTicks : minTicks;
            [p moveToPoint:CGPointMake(85 + r0 * sin(a), 74 - r0 * cos(a))];
            [p addLineToPoint:CGPointMake(85 + r1 * sin(a), 74 - r1 * cos(a))];
        }
        CAShapeLayer *tm = [CAShapeLayer layer];
        tm.name = @"tick";
        tm.path = minTicks.CGPath;
        tm.fillColor = [UIColor clearColor].CGColor;
        tm.strokeColor = [ink colorWithAlphaComponent:0.45].CGColor;
        tm.lineWidth = 1.0;
        [face addSublayer:tm];
        CAShapeLayer *th = [CAShapeLayer layer];
        th.name = @"tickh";
        th.path = hourTicks.CGPath;
        th.fillColor = [UIColor clearColor].CGColor;
        th.strokeColor = ink.CGColor;
        th.lineWidth = 2.6;
        th.lineCap = kCALineCapRound;
        [face addSublayer:th];
        NSArray *nums = @[@"12", @"3", @"6", @"9"];
        for (int k = 0; k < 4; k++) {
            CATextLayer *t = [CATextLayer layer];
            t.name = @"num";
            t.string = nums[k];
            t.font = (__bridge CFTypeRef)@"HelveticaNeue-Medium";
            t.fontSize = 23;
            t.alignmentMode = kCAAlignmentCenter;
            t.foregroundColor = ink.CGColor;
            t.contentsScale = [UIScreen mainScreen].scale;
            double a = k * M_PI / 2.0;
            t.bounds = CGRectMake(0, 0, 40, 28);
            t.position = CGPointMake(85 + 46.0 * sin(a), 74 - 46.0 * cos(a) + 1.0);
            [face addSublayer:t];
        }
        // aiguilles heure et minute : epaisses, plus fines pres du centre
        double hw[2] = {7.0, 5.4}, hl[2] = {38.0, 56.0};
        NSString *hn[2] = {@"h", @"m"};
        for (int k = 0; k < 2; k++) {
            CAShapeLayer *hd = [CAShapeLayer layer];
            hd.name = hn[k];
            hd.bounds = CGRectMake(0, 0, hw[k], hl[k]);
            hd.anchorPoint = CGPointMake(0.5, 1.0);
            hd.position = CGPointMake(85, 74);
            UIBezierPath *hp = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, hw[k], hl[k] * 0.72) cornerRadius:hw[k] / 2.0];
            double nw = hw[k] * 0.42;
            [hp appendPath:[UIBezierPath bezierPathWithRect:CGRectMake((hw[k] - nw) / 2.0, hl[k] * 0.6, nw, hl[k] * 0.4)]];
            hd.path = hp.CGPath;
            hd.fillColor = ink.CGColor;
            [face addSublayer:hd];
        }
        // trotteuse orange avec une petite queue
        CAShapeLayer *sc = [CAShapeLayer layer];
        sc.name = @"s";
        sc.bounds = CGRectMake(0, 0, 1.8, 72.0);
        sc.anchorPoint = CGPointMake(0.5, 62.0 / 72.0);
        sc.position = CGPointMake(85, 74);
        sc.path = [UIBezierPath bezierPathWithRoundedRect:sc.bounds cornerRadius:0.9].CGPath;
        sc.fillColor = MWRGB(1.0, 0.58, 0.0).CGColor;
        [face addSublayer:sc];
        // centre « donut » orange
        CAShapeLayer *dot = [CAShapeLayer layer];
        dot.name = @"dot";
        UIBezierPath *dp = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(85 - 5.0, 74 - 5.0, 10, 10)];
        [dp appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(85 - 2.0, 74 - 2.0, 4, 4)]];
        dot.path = dp.CGPath;
        dot.fillRule = kCAFillRuleEvenOdd;
        dot.fillColor = MWRGB(1.0, 0.58, 0.0).CGColor;
        [face addSublayer:dot];
        self.ringTrack = face;
        [self.layer addSublayer:face];
    } else if ([type isEqualToString:@"batterie"]) {
        // style iOS 18 : fond sombre, anneaux verts avec l'icone de l'appareil ; tout est dessine sur la vraie taille du widget (voir drawBattery)
        [self setGradFrom:MWRGB(0.12, 0.12, 0.13) to:MWRGB(0.09, 0.09, 0.10)];
        for (UILabel *bl in @[self.cityLabel, self.tempLabel, self.iconLabel, self.condLabel, self.hiloLabel, self.statusLabel]) bl.hidden = YES;
    } else if ([type isEqualToString:@"stockage"]) {
        [self setGradFrom:MWRGB(0.12, 0.12, 0.13) to:MWRGB(0.10, 0.10, 0.11)];
        self.cityLabel.text = MWL(@"Stockage");
        [self setupRingWithColor:MWRGB(0.25, 0.60, 1.0)];
    } else if ([type isEqualToString:@"memoire"]) {
        [self setGradFrom:MWRGB(0.12, 0.12, 0.13) to:MWRGB(0.10, 0.10, 0.11)];
        self.cityLabel.text = MWL(@"Mémoire (RAM)");
        [self setupRingWithColor:MWRGB(1.0, 0.62, 0.0)];
    } else if ([type isEqualToString:@"date"]) {
        [self setGradFrom:MWRGB(0.99, 0.99, 1.0) to:MWRGB(0.95, 0.95, 0.97)];
        w1 = [UIColor colorWithWhite:0.08 alpha:1.0];
        w2 = [UIColor colorWithWhite:0.15 alpha:0.9];
        w3 = [UIColor colorWithWhite:0.3 alpha:0.7];
        self.tempLabel.frame = CGRectMake(14, 28, 142, 68);
        self.tempLabel.font = MWSysFont(58, -0.4);
        self.iconLabel.hidden = YES;
        self.condLabel.frame = CGRectMake(14, 100, 142, 18);
    } else if ([type isEqualToString:@"mois"]) {
        [self setGradFrom:MWRGB(0.12, 0.12, 0.13) to:MWRGB(0.09, 0.09, 0.10)];
        self.tempLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.bodyLabel.hidden = NO;
        self.bodyLabel.frame = CGRectMake(12, 30, 146, 108);
    } else if ([type isEqualToString:@"previsions"]) {
        [self setGradFrom:MWRGB(0.27, 0.60, 0.96) to:MWRGB(0.12, 0.40, 0.86)];
        self.cityLabel.text = [NSString stringWithFormat:@"%@ · %@", MWL(@"Prévisions"), gCity ?: kMWCity];
        self.tempLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.bodyLabel.hidden = NO;
        self.bodyLabel.font = [UIFont fontWithName:@"Menlo" size:12] ?: [UIFont systemFontOfSize:12];
        self.bodyLabel.text = MWL(@"Chargement...");
        self.bodyLabel.frame = CGRectMake(14, 32, 146, 100);
    } else if ([type isEqualToString:@"photo"]) {
        [self setGradFrom:MWRGB(0.42, 0.44, 0.52) to:MWRGB(0.22, 0.23, 0.30)];
        self.cityLabel.hidden = YES;
        self.tempLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.iconLabel.frame = CGRectMake(14, 24, 142, 58);
        self.iconLabel.font = [UIFont systemFontOfSize:46];
        self.iconLabel.text = @"📷";
        self.condLabel.frame = CGRectMake(10, 88, 150, 36);
        self.condLabel.numberOfLines = 2;
        self.condLabel.textAlignment = NSTextAlignmentCenter;
        self.condLabel.adjustsFontSizeToFitWidth = NO;
        self.condLabel.font = [UIFont systemFontOfSize:12];
        self.condLabel.text = MWL(@"Touche pour choisir une photo");
        self.photoView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, kMWBaseW, kMWBaseH)];
        self.photoView.contentMode = UIViewContentModeScaleAspectFill;
        self.photoView.clipsToBounds = YES;
        self.photoView.hidden = YES;
        [self insertSubview:self.photoView atIndex:0];
    } else if ([type isEqualToString:@"musique"]) {
        // facon iPad : la pochette remplit tout le widget, un degrade sombre en bas, titre et artiste a gauche, boutons a droite
        [self setGradFrom:MWRGB(0.55, 0.12, 0.22) to:MWRGB(0.16, 0.05, 0.10)];
        self.tempLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.artView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, kMWBaseW, kMWBaseH)];
        self.artView.backgroundColor = [UIColor clearColor];
        self.artView.contentMode = UIViewContentModeScaleAspectFill;
        self.artView.clipsToBounds = YES;
        CAGradientLayer *sh = [CAGradientLayer layer];
        sh.name = @"mshade";
        sh.colors = @[(id)[UIColor colorWithWhite:0.0 alpha:0.0].CGColor, (id)[UIColor colorWithWhite:0.0 alpha:0.72].CGColor];
        sh.frame = CGRectMake(0, kMWBaseH * 0.35, kMWBaseW, kMWBaseH * 0.65);
        [self.artView.layer addSublayer:sh];
        [self insertSubview:self.artView atIndex:0];
        [extra addObject:self.artView];
        self.iconLabel.frame = CGRectMake(12, 8, 28, 26);
        self.iconLabel.font = [UIFont systemFontOfSize:22];
        self.iconLabel.textAlignment = NSTextAlignmentLeft;
        self.iconLabel.text = @"\u266B";
        self.cityLabel.frame = CGRectMake(12, 88, 68, 36);
        self.cityLabel.numberOfLines = 2;
        self.cityLabel.adjustsFontSizeToFitWidth = NO;
        self.cityLabel.font = [UIFont boldSystemFontOfSize:13];
        self.cityLabel.text = MWL(@"Musique");
        self.condLabel.frame = CGRectMake(12, 126, 68, 14);
        self.condLabel.font = [UIFont systemFontOfSize:11];
        self.condLabel.adjustsFontSizeToFitWidth = NO;
        self.condLabel.text = MWL(@"Rien en lecture");
        for (UILabel *ml in @[self.cityLabel, self.condLabel, self.iconLabel]) {
            ml.layer.shadowColor = [UIColor blackColor].CGColor;
            ml.layer.shadowOpacity = 0.55;
            ml.layer.shadowRadius = 2.0;
            ml.layer.shadowOffset = CGSizeMake(0, 1);
        }
        self.prevBtn = [self makeMusicButton:0 frame:CGRectMake(84, 106, 22, 22) tag:1];
        self.playBtn = [self makeMusicButton:1 frame:CGRectMake(108, 100, 34, 34) tag:2];
        self.nextBtn = [self makeMusicButton:3 frame:CGRectMake(144, 106, 22, 22) tag:3];
        [extra addObjectsFromArray:@[self.prevBtn, self.playBtn, self.nextBtn]];
    } else if ([type isEqualToString:@"lune"]) {
        [self setGradFrom:MWRGB(0.12, 0.14, 0.34) to:MWRGB(0.03, 0.04, 0.13)];
        self.cityLabel.text = MWL(@"Lune");
        self.iconLabel.frame = CGRectMake(12, 34, 70, 64);
        self.iconLabel.font = [UIFont systemFontOfSize:54];
        self.tempLabel.frame = CGRectMake(88, 40, 72, 40);
        self.tempLabel.font = MWSysFont(26, 0.23);
        self.condLabel.frame = CGRectMake(14, 108, 142, 18);
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
    } else if ([type isEqualToString:@"decompte"]) {
        [self setGradFrom:MWRGB(1.0, 0.62, 0.18) to:MWRGB(0.95, 0.28, 0.22)];
        self.cityLabel.text = MWL(@"Nouvel An");
        self.tempLabel.frame = CGRectMake(14, 28, 142, 68);
        self.tempLabel.font = MWSysFont(58, -0.4);
        self.iconLabel.hidden = YES;
        self.condLabel.frame = CGRectMake(14, 100, 142, 18);
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
    } else if (MWIsClickType(type)) {
        [self buildClick:type];
    } else {
        [self setGradFrom:MWRGB(0.27, 0.60, 0.96) to:MWRGB(0.12, 0.40, 0.86)];
        self.cityLabel.text = gCity ?: kMWCity;
        self.tempLabel.text = @"--°";
        self.statusLabel.text = MWL(@"Chargement...");
    }
    self.cityLabel.textColor = w1;
    self.tempLabel.textColor = w1;
    self.iconLabel.textColor = w1;
    self.condLabel.textColor = w2;
    self.hiloLabel.textColor = w2;
    self.statusLabel.textColor = w3;
    self.bodyLabel.textColor = w2;
    if ([type isEqualToString:@"date"]) self.cityLabel.textColor = [UIColor colorWithRed:0.92 green:0.2 blue:0.2 alpha:1.0];
    if ([type isEqualToString:@"mois"]) self.cityLabel.textColor = [UIColor colorWithRed:1.0 green:0.35 blue:0.3 alpha:1.0];
    if ([type isEqualToString:@"calendrier"]) self.cityLabel.textColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:1.0];
    if ([type isEqualToString:@"rappels"]) self.cityLabel.textColor = [UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:1.0];
    if ([type isEqualToString:@"notes"]) self.cityLabel.textColor = [UIColor colorWithRed:0.72 green:0.52 blue:0.0 alpha:1.0];
    if ([type isEqualToString:@"actus"]) self.cityLabel.textColor = [UIColor colorWithRed:1.0 green:0.27 blue:0.35 alpha:1.0];

    self.natText = @[self.cityLabel.textColor, self.tempLabel.textColor, self.iconLabel.textColor, self.condLabel.textColor, self.hiloLabel.textColor, self.statusLabel.textColor, self.bodyLabel.textColor];   // couleurs d'origine (pour revenir a « Original »)

    // tout le contenu grandit avec le widget : on garde les cadres et tailles de police de base
    NSMutableArray *views = [NSMutableArray arrayWithArray:@[self.cityLabel, self.tempLabel, self.iconLabel, self.condLabel, self.hiloLabel, self.statusLabel, self.bodyLabel]];
    [views addObjectsFromArray:extra];
    NSMutableArray *frames = [NSMutableArray array], *sizes = [NSMutableArray array];
    for (UIView *v in views) {
        [frames addObject:[NSValue valueWithCGRect:v.frame]];
        CGFloat fs = 0;
        if ([v isKindOfClass:[UILabel class]]) fs = ((UILabel *)v).font.pointSize;
        else if ([v isKindOfClass:[UIButton class]]) fs = ((UIButton *)v).titleLabel.font.pointSize;
        [sizes addObject:@(fs)];
    }
    self.tracked = views;
    self.baseFrames = frames;
    self.baseSizes = sizes;

    // croix de suppression (edition), en haut a droite
    self.delButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.delButton.frame = CGRectMake(kMWBaseW - 34, 6, 28, 28);
    self.delButton.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
    self.delButton.layer.cornerRadius = 14.0;
    [self.delButton setTitle:@"\u2212" forState:UIControlStateNormal];
    [self.delButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.delButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [self.delButton addTarget:gMgr action:@selector(deleteTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.delButton.hidden = YES;
    [self addSubview:self.delButton];

    // bouton palette (edition) : choisir la couleur du widget
    self.colorButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.colorButton.frame = CGRectMake(kMWBaseW - 68, 6, 28, 28);
    self.colorButton.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
    self.colorButton.layer.cornerRadius = 14.0;
    [self.colorButton setTitle:@"\U0001F3A8" forState:UIControlStateNormal];
    self.colorButton.titleLabel.font = [UIFont systemFontOfSize:14];
    [self.colorButton addTarget:gMgr action:@selector(colorTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.colorButton.hidden = YES;
    [self addSubview:self.colorButton];

    // poignees d'angle pour agrandir : bas droite (1) et haut gauche (2)
    self.handleBR = [self makeHandle:YES tag:901];
    self.handleTL = [self makeHandle:NO tag:902];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:gMgr action:@selector(widgetLongPress:)];
    lp.minimumPressDuration = 0.6;
    lp.delegate = gMgr;
    [self addGestureRecognizer:lp];
    UITapGestureRecognizer *tp = [[UITapGestureRecognizer alloc] initWithTarget:gMgr action:@selector(widgetTap:)];
    tp.delegate = gMgr;
    [self addGestureRecognizer:tp];
    UIPanGestureRecognizer *pn = [[UIPanGestureRecognizer alloc] initWithTarget:gMgr action:@selector(widgetPan:)];
    pn.maximumNumberOfTouches = 1;
    pn.delegate = gMgr;
    [self addGestureRecognizer:pn];
    return self;
}

// le contenu s'adapte a la taille du widget : tout grandit ensemble, le fond remplit tout
- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    self.grad.frame = self.bounds;
    self.photoView.frame = self.bounds;
    CGFloat s = MAX(0.8, MIN(2.6, MIN(W / kMWBaseW, H / kMWBaseH)));
    CGFloat ox = (W - kMWBaseW * s) / 2.0, oy = (H - kMWBaseH * s) / 2.0;
    for (NSUInteger i = 0; i < self.tracked.count; i++) {
        UIView *v = self.tracked[i];
        CGRect f = [self.baseFrames[i] CGRectValue];
        v.frame = CGRectMake(ox + f.origin.x * s, oy + f.origin.y * s, f.size.width * s, f.size.height * s);
        CGFloat fs = [self.baseSizes[i] doubleValue];
        if (fs > 0) {
            if ([v isKindOfClass:[UILabel class]]) {
                UILabel *l = (UILabel *)v;
                if (fabs(l.font.pointSize - fs * s) > 0.2 && ![self.type isEqualToString:@"mois"]) l.font = [l.font fontWithSize:fs * s];
            } else if ([v isKindOfClass:[UIButton class]]) {
                UIButton *b = (UIButton *)v;
                b.titleLabel.font = [b.titleLabel.font fontWithSize:fs * s];
            }
        }
    }
    if (self.ringTrack) {
        CATransform3D t = CATransform3DMakeScale(s, s, 1.0);
        CGPoint pos = CGPointMake(ox + kMWBaseW * s / 2.0, oy + kMWBaseH * s / 2.0);
        self.ringTrack.position = pos;
        self.ringProgress.position = pos;
        self.ringTrack.transform = t;
        self.ringProgress.transform = t;
    }
    if (self.artView && [self.type isEqualToString:@"musique"]) {
        self.artView.frame = self.bounds;
        for (CALayer *sl in self.artView.layer.sublayers) {
            if ([sl.name isEqualToString:@"mshade"]) sl.frame = CGRectMake(0, H * 0.35, W, H * 0.65);
        }
    }
    if (self.clickViews.count) [self layoutClick];
    if ([self.type isEqualToString:@"batterie"] && self.batDevs.count && !CGSizeEqualToSize(self.batSize, self.bounds.size)) [self drawBattery];
    self.delButton.frame = CGRectMake(W - 34, 6, 28, 28);
    self.colorButton.frame = CGRectMake(W - 68, 6, 28, 28);
    self.handleBR.frame = CGRectMake(W - 44, H - 44, 44, 44);
    self.handleTL.frame = CGRectMake(0, 0, 44, 44);
    [CATransaction commit];
    if ([self.type isEqualToString:@"mois"] && fabs(self.curScale - s) > 0.02) {
        self.curScale = s;
        [self refresh];
    }
    self.curScale = s;
}

// ----- widgets cliquables -----
- (UIButton *)makeClickButton:(NSString *)key glyph:(NSString *)g {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.accessibilityIdentifier = key;
    [b setTitle:g forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:24];
    b.layer.masksToBounds = YES;
    [b addTarget:gMgr action:@selector(clickTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}

- (UILabel *)makeClickLabel:(NSInteger)tag align:(NSTextAlignment)al {
    UILabel *l = [[UILabel alloc] init];
    l.backgroundColor = [UIColor clearColor];
    l.textAlignment = al;
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.6;
    l.tag = tag;   // 1 = texte principal, 2 = texte secondaire
    [self addSubview:l];
    return l;
}

- (void)buildClick:(NSString *)type {
    for (UILabel *l in @[self.cityLabel, self.tempLabel, self.iconLabel, self.condLabel, self.hiloLabel, self.statusLabel]) l.hidden = YES;
    [self setGradFrom:MWRGB(0.22, 0.23, 0.27) to:MWRGB(0.11, 0.11, 0.14)];
    NSMutableArray *cv = [NSMutableArray array];
    if ([type isEqualToString:@"wifi"]) {
        UIButton *b = [self makeClickButton:@"wifi" glyph:@"\U0001F4F6"];
        UILabel *t = [self makeClickLabel:1 align:NSTextAlignmentLeft];
        UILabel *st = [self makeClickLabel:2 align:NSTextAlignmentLeft];
        t.text = @"Wi-Fi";
        [cv addObjectsFromArray:@[b, t, st]];
    } else if ([type isEqualToString:@"luminosite"]) {
        UILabel *ic = [self makeClickLabel:1 align:NSTextAlignmentLeft];
        ic.text = @"\u2600\uFE0F";
        UILabel *pc = [self makeClickLabel:1 align:NSTextAlignmentRight];
        UISlider *sl = [[UISlider alloc] init];
        sl.minimumValue = 0.05;
        sl.maximumValue = 1.0;
        sl.minimumTrackTintColor = MWRGB(0.04, 0.52, 1.0);
        [sl addTarget:gMgr action:@selector(clickSlider:) forControlEvents:UIControlEventValueChanged];
        [self addSubview:sl];
        UILabel *t = [self makeClickLabel:1 align:NSTextAlignmentLeft];
        t.text = MWL(@"Luminosité");
        [cv addObjectsFromArray:@[ic, pc, sl, t]];
    } else if ([type isEqualToString:@"controles"]) {
        NSArray *keys = @[@"wifi", @"bt", @"rot", @"avion"];
        NSArray *glyphs = @[@"\U0001F4F6", @"\U0001F535", @"\U0001F512", @"\u2708\uFE0F"];
        NSArray *names = @[@"Wi-Fi", @"Bluetooth", MWL(@"Rotation"), MWL(@"Avion")];
        for (int i = 0; i < 4; i++) {
            UIButton *b = [self makeClickButton:keys[i] glyph:glyphs[i]];
            UILabel *l = [self makeClickLabel:1 align:NSTextAlignmentCenter];
            l.text = names[i];
            UILabel *st = [self makeClickLabel:2 align:NSTextAlignmentCenter];   // etat (Active / Desactive), visible seulement en grand
            [cv addObjectsFromArray:@[b, l, st]];
        }
    } else if ([type isEqualToString:@"horlogemonde"]) {
        for (int i = 0; i < 4; i++) {
            UIView *host = [[UIView alloc] init];
            host.userInteractionEnabled = NO;
            NSArray *names = @[@"face", @"tk", @"h", @"m", @"dot"];
            for (NSString *n in names) {
                CAShapeLayer *l = [CAShapeLayer layer];
                l.name = n;
                l.fillColor = [UIColor clearColor].CGColor;
                l.lineCap = kCALineCapRound;
                [host.layer addSublayer:l];
            }
            [self addSubview:host];
            UILabel *cl = [self makeClickLabel:1 align:NSTextAlignmentCenter];
            UILabel *ol = [self makeClickLabel:2 align:NSTextAlignmentCenter];
            [cv addObjectsFromArray:@[host, cl, ol]];
        }
    }
    self.clickViews = cv;
}

- (void)layoutClick {
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGFloat s = MAX(0.8, MIN(2.6, MIN(W / kMWBaseW, H / kMWBaseH)));
    CGFloat pad = MIN(W, H) * 0.09;
    NSArray *cv = self.clickViews;
    if ([self.type isEqualToString:@"wifi"] && cv.count == 3) {
        UIButton *b = cv[0]; UILabel *t = cv[1], *st = cv[2];
        CGFloat d = MIN(W, H) * 0.42;
        b.frame = CGRectMake(pad, pad, d, d);
        b.layer.cornerRadius = d / 2.0;
        b.titleLabel.font = [UIFont systemFontOfSize:d * 0.45];
        t.frame = CGRectMake(pad, H - pad - 38.0 * s, W - 2 * pad, 20.0 * s);
        t.font = [UIFont boldSystemFontOfSize:15.0 * s];
        st.frame = CGRectMake(pad, H - pad - 18.0 * s, W - 2 * pad, 16.0 * s);
        st.font = [UIFont systemFontOfSize:12.0 * s];
    } else if ([self.type isEqualToString:@"luminosite"] && cv.count == 4) {
        UILabel *ic = cv[0], *pc = cv[1], *t = cv[3];
        UISlider *sl = cv[2];
        ic.frame = CGRectMake(pad, pad, 44.0 * s, 34.0 * s);
        ic.font = [UIFont systemFontOfSize:26.0 * s];
        pc.frame = CGRectMake(pad + 44.0 * s, pad, W - 2 * pad - 44.0 * s, 34.0 * s);
        pc.font = [UIFont boldSystemFontOfSize:24.0 * s];
        sl.frame = CGRectMake(pad, H - pad - 52.0 * s, W - 2 * pad, 30.0 * s);
        t.frame = CGRectMake(pad, H - pad - 20.0 * s, W - 2 * pad, 18.0 * s);
        t.font = [UIFont boldSystemFontOfSize:15.0 * s];
    } else if ([self.type isEqualToString:@"controles"] && cv.count == 12) {
        // Petit (1x1) : 4 icones en 2x2 sans texte | Moyen (2x1, tres large) : une ligne avec les noms | Grand (2x2) : 4 tuiles avec nom + etat
        BOOL row = (W > H * 1.8);
        BOOL grid = (!row && W < 250.0);
        BOOL tiles = (!row && !grid);
        for (int i = 0; i < 4; i++) {
            UIButton *b = cv[i * 3]; UILabel *l = cv[i * 3 + 1], *st = cv[i * 3 + 2];
            l.hidden = grid;
            st.hidden = !tiles;
            b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
            b.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
            b.contentEdgeInsets = UIEdgeInsetsZero;
            l.textAlignment = NSTextAlignmentCenter;
            if (row) {
                CGFloat cw = W / 4.0;
                CGFloat d = MIN(H * 0.46, cw * 0.78);
                CGFloat total = d + 6.0 + 14.0 * s;
                CGFloat top = (H - total) / 2.0;
                b.frame = CGRectMake(cw * i + (cw - d) / 2.0, top, d, d);
                b.layer.cornerRadius = d / 2.0;
                b.titleLabel.font = [UIFont systemFontOfSize:d * 0.46];
                l.frame = CGRectMake(cw * i, top + d + 6.0, cw, 14.0 * s);
                l.font = [UIFont systemFontOfSize:11.0 * s];
            } else if (grid) {
                CGFloat gap = 8.0, side = MIN(W, H);
                CGFloat d = (side - 2.0 * (side * 0.12) - gap) / 2.0;
                CGFloat tot = 2.0 * d + gap;
                CGFloat ox = (W - tot) / 2.0, oy = (H - tot) / 2.0;
                b.frame = CGRectMake(ox + (i % 2) * (d + gap), oy + (i / 2) * (d + gap), d, d);
                b.layer.cornerRadius = d / 2.0;
                b.titleLabel.font = [UIFont systemFontOfSize:d * 0.46];
            } else {
                CGFloat pad = 12.0, gap = 8.0;
                CGFloat tw = (W - 2.0 * pad - gap) / 2.0, th = (H - 2.0 * pad - gap) / 2.0;
                CGFloat x = pad + (i % 2) * (tw + gap), y = pad + (i / 2) * (th + gap);
                b.frame = CGRectMake(x, y, tw, th);
                b.layer.cornerRadius = MIN(tw, th) * 0.2;
                b.titleLabel.font = [UIFont systemFontOfSize:MIN(30.0, th * 0.3)];
                b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
                b.contentVerticalAlignment = UIControlContentVerticalAlignmentTop;
                b.contentEdgeInsets = UIEdgeInsetsMake(th * 0.1, tw * 0.1, 0, 0);
                CGFloat fl = MAX(11.0, MIN(16.0, th * 0.12)), fs = MAX(10.0, MIN(13.0, th * 0.095));
                CGFloat sy = y + th - fs * 1.3 - th * 0.08;
                st.frame = CGRectMake(x + tw * 0.1, sy, tw * 0.85, fs * 1.3);
                st.font = [UIFont systemFontOfSize:fs];
                st.textAlignment = NSTextAlignmentLeft;
                l.frame = CGRectMake(x + tw * 0.1, sy - fl * 1.3, tw * 0.85, fl * 1.3);
                l.font = [UIFont boldSystemFontOfSize:fl];
                l.textAlignment = NSTextAlignmentLeft;
            }
        }
    } else if ([self.type isEqualToString:@"horlogemonde"] && cv.count == 12) {
        CGFloat cw = W / 4.0;
        CGFloat d = MIN(cw - 14.0, H * 0.52);
        CGFloat total = d + 4.0 + 15.0 * s + 13.0 * s;
        CGFloat top = (H - total) / 2.0;
        for (int i = 0; i < 4; i++) {
            UIView *host = cv[i * 3]; UILabel *cl = cv[i * 3 + 1], *ol = cv[i * 3 + 2];
            host.frame = CGRectMake(cw * i + (cw - d) / 2.0, top, d, d);
            cl.frame = CGRectMake(cw * i + 2, top + d + 4.0, cw - 4, 15.0 * s);
            cl.font = [UIFont boldSystemFontOfSize:12.0 * s];
            ol.frame = CGRectMake(cw * i + 2, top + d + 4.0 + 15.0 * s, cw - 4, 13.0 * s);
            ol.font = [UIFont systemFontOfSize:10.0 * s];
        }
    }
    [self refreshClick];
}

// aiguilles, ticks et decalage horaire de l'horloge mondiale
- (void)updateWorldClock:(UIColor *)ink {
    NSArray *zones = MWWorldZones();
    NSArray *cv = self.clickViews;
    NSDate *now = [NSDate date];
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    NSTimeZone *loc = [NSTimeZone localTimeZone];
    cal.timeZone = loc;
    NSInteger localDay = [cal ordinalityOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitEra forDate:now];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (int i = 0; i < 4 && i * 3 + 2 < (int)cv.count; i++) {
        NSDictionary *z = zones[i];
        NSTimeZone *tz = z[@"tz"];
        UIView *host = cv[i * 3]; UILabel *cl = cv[i * 3 + 1], *ol = cv[i * 3 + 2];
        cal.timeZone = tz;
        NSDateComponents *c = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:now];
        NSInteger cityDay = [cal ordinalityOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitEra forDate:now];
        BOOL day = (c.hour >= 6 && c.hour < 18);
        CGFloat d = host.bounds.size.width;
        if (d < 4.0) continue;
        CGPoint ctr = CGPointMake(d / 2.0, d / 2.0);
        UIColor *face = day ? [UIColor colorWithWhite:0.97 alpha:1.0] : [UIColor colorWithWhite:0.08 alpha:1.0];
        UIColor *hand = day ? [UIColor colorWithWhite:0.08 alpha:1.0] : [UIColor colorWithWhite:0.97 alpha:1.0];
        double mn = c.minute, hr = (c.hour % 12) + mn / 60.0;
        for (CALayer *l in host.layer.sublayers) {
            CAShapeLayer *sl = (CAShapeLayer *)l;
            if ([l.name isEqualToString:@"face"]) {
                sl.frame = CGRectMake(0, 0, d, d);
                sl.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, d, d)].CGPath;
                sl.fillColor = face.CGColor;
            } else if ([l.name isEqualToString:@"tk"]) {
                sl.frame = CGRectMake(0, 0, d, d);
                UIBezierPath *p = [UIBezierPath bezierPath];
                for (int k = 0; k < 12; k++) {
                    double a = k * M_PI / 6.0;
                    double r0 = d * (k % 3 == 0 ? 0.37 : 0.41), r1 = d * 0.46;
                    [p moveToPoint:CGPointMake(ctr.x + r0 * sin(a), ctr.y - r0 * cos(a))];
                    [p addLineToPoint:CGPointMake(ctr.x + r1 * sin(a), ctr.y - r1 * cos(a))];
                }
                sl.path = p.CGPath;
                sl.strokeColor = [hand colorWithAlphaComponent:0.5].CGColor;
                sl.lineWidth = MAX(1.0, d * 0.02);
            } else if ([l.name isEqualToString:@"h"] || [l.name isEqualToString:@"m"]) {
                BOOL isH = [l.name isEqualToString:@"h"];
                double len = d * (isH ? 0.26 : 0.38);
                UIBezierPath *p = [UIBezierPath bezierPath];
                [p moveToPoint:CGPointMake(0, 0)];
                [p addLineToPoint:CGPointMake(0, -len)];
                sl.frame = CGRectMake(0, 0, 0, 0);
                sl.position = ctr;
                sl.path = p.CGPath;
                sl.strokeColor = hand.CGColor;
                sl.lineWidth = d * (isH ? 0.06 : 0.04);
                sl.transform = CATransform3DMakeRotation(isH ? hr * M_PI / 6.0 : mn * M_PI / 30.0, 0, 0, 1);
            } else if ([l.name isEqualToString:@"dot"]) {
                sl.frame = CGRectMake(0, 0, d, d);
                sl.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(ctr.x - d * 0.035, ctr.y - d * 0.035, d * 0.07, d * 0.07)].CGPath;
                sl.fillColor = MWRGB(1.0, 0.58, 0.0).CGColor;
            }
        }
        cl.text = (i == 0) ? (gCity ?: kMWCity) : z[@"n"];
        NSInteger secs = (NSInteger)([tz secondsFromGMTForDate:now] - [loc secondsFromGMTForDate:now]);
        NSInteger am = labs((long)secs) / 60;
        NSString *sign = secs < 0 ? @"-" : @"+";
        NSString *off = (am % 60 == 0) ? [NSString stringWithFormat:@"%@%ld h", sign, (long)(am / 60)] : [NSString stringWithFormat:@"%@%ld:%02ld h", sign, (long)(am / 60), (long)(am % 60)];
        NSInteger dd = cityDay - localDay;
        NSString *dn = dd < 0 ? MWL(@"Hier") : (dd > 0 ? MWL(@"Demain") : MWL(@"Aujourd'hui"));
        ol.text = [NSString stringWithFormat:@"%@, %@", dn, off];
    }
    [CATransaction commit];
}

- (void)refreshClick {
    if (!self.clickViews.count) return;
    @try {
        BOOL light = NO;
        BOOL t = MWTintColors(self.tintIndex, NULL, NULL, &light);
        UIColor *ink = (t && light) ? [UIColor colorWithWhite:0.08 alpha:1.0] : [UIColor whiteColor];
        UIColor *sub = [ink colorWithAlphaComponent:0.7];
        UIColor *offBg = (t && light) ? [UIColor colorWithWhite:0.0 alpha:0.12] : [UIColor colorWithWhite:1.0 alpha:0.20];
        UIColor *onBg = MWRGB(0.04, 0.52, 1.0);
        for (UIView *v in self.clickViews) {
            if ([v isKindOfClass:[UIButton class]]) {
                UIButton *b = (UIButton *)v;
                BOOL on = MWToggleGet(b.accessibilityIdentifier);
                b.backgroundColor = on ? onBg : offBg;
                b.alpha = on ? 1.0 : 0.9;
                if ([self.type isEqualToString:@"wifi"]) {
                    for (UIView *o in self.clickViews) if ([o isKindOfClass:[UILabel class]] && o.tag == 2) ((UILabel *)o).text = on ? MWL(@"Activé") : MWL(@"Désactivé");
                }
            } else if ([v isKindOfClass:[UILabel class]]) {
                ((UILabel *)v).textColor = (v.tag == 2) ? sub : ink;
            } else if ([v isKindOfClass:[UISlider class]]) {
                UISlider *sl = (UISlider *)v;
                if (!sl.tracking) sl.value = (float)[UIScreen mainScreen].brightness;
                for (UIView *o in self.clickViews) {
                    if ([o isKindOfClass:[UILabel class]] && ((UILabel *)o).textAlignment == NSTextAlignmentRight) ((UILabel *)o).text = [NSString stringWithFormat:@"%d%%", (int)lroundf(sl.value * 100.0f)];
                }
            }
        }
        if ([self.type isEqualToString:@"controles"] && self.clickViews.count == 12) {
            for (int i = 0; i < 4; i++) {
                UIButton *cb = self.clickViews[i * 3]; UILabel *cst = self.clickViews[i * 3 + 2];
                cst.text = MWToggleGet(cb.accessibilityIdentifier) ? MWL(@"Activé") : MWL(@"Désactivé");
            }
        }
        if ([self.type isEqualToString:@"horlogemonde"]) [self updateWorldClock:ink];
    } @catch (...) {}
}

- (void)applyInfo:(NSDictionary *)info stale:(BOOL)stale {
    @try {
        if ([self.type isEqualToString:@"previsions"]) {
            NSArray *days = info[@"days"];
            if (![days isKindOfClass:[NSArray class]] || !days.count) { self.bodyLabel.text = MWL(@"Pas de prévisions"); return; }
            NSMutableArray *lines = [NSMutableArray array];
            for (NSDictionary *d in days) {
                [lines addObject:[NSString stringWithFormat:@"%@ %@ %d°/%d°", d[@"d"], MWEmoji([d[@"c"] intValue], YES),
                                  MWT([d[@"mx"] doubleValue]), MWT([d[@"mn"] doubleValue])]];
            }
            self.bodyLabel.text = [lines componentsJoinedByString:@"\n"];
            return;
        }
        int code = [info[@"code"] intValue];
        BOOL day = [info[@"day"] intValue] != 0;
        self.tempLabel.text = [NSString stringWithFormat:@"%d°", MWT([info[@"temp"] doubleValue])];
        self.iconLabel.text = MWEmoji(code, day);
        self.condLabel.text = MWText(code);
        if (info[@"max"] && info[@"min"]) {
            self.hiloLabel.text = [NSString stringWithFormat:@"%@ %d°  %@ %d°", MWL(@"Max"), MWT([info[@"max"] doubleValue]), MWL(@"Min"), MWT([info[@"min"] doubleValue])];
        } else {
            self.hiloLabel.text = @"";
        }
        if (day) [self setGradFrom:MWRGB(0.27, 0.60, 0.96) to:MWRGB(0.12, 0.40, 0.86)];
        else [self setGradFrom:MWRGB(0.09, 0.11, 0.26) to:MWRGB(0.02, 0.03, 0.10)];
        if (stale) {
            self.statusLabel.text = MWL(@"Hors ligne (dernière météo)");
        } else {
            NSDateFormatter *f = [[NSDateFormatter alloc] init];
            f.dateFormat = MWTimeFormat();
            self.statusLabel.text = [NSString stringWithFormat:@"%@ %@", MWL(@"Mise à jour"), [f stringFromDate:[NSDate date]]];
        }
    } @catch (...) {}
}

- (void)showStatus:(NSString *)s {
    if ([self.type isEqualToString:@"previsions"]) self.bodyLabel.text = s;
    else self.statusLabel.text = s;
}

- (void)applyPhoto {
    UIImage *im = self.photoPath.length ? MWLoadScaled(self.photoPath, 700) : nil;
    self.photoView.backgroundColor = [UIColor clearColor];
    self.photoView.image = im;
    self.photoView.hidden = (im == nil);
    self.iconLabel.hidden = (im != nil);
    self.condLabel.hidden = (im != nil);
    self.condLabel.text = (self.photoPath.length && !im) ? @"Photo illisible, touche pour en choisir une autre" : MWL(@"Touche pour choisir une photo");
}

- (void)refreshMonth {
    NSLocale *fr = [NSLocale currentLocale];
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    NSDate *now = [NSDate date];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:now];
    NSInteger today = c.day;
    c.day = 1;
    NSDate *first = [cal dateFromComponents:c];
    NSInteger wd = [cal component:NSCalendarUnitWeekday fromDate:first];   // 1 = dimanche
    NSInteger fw = [[NSCalendar currentCalendar] firstWeekday];             // 1er jour de la semaine selon la region
    NSInteger lead = (wd - fw + 7) % 7;
    NSInteger nb = [cal rangeOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitMonth forDate:first].length;

    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = fr;
    f.dateFormat = MWDateTpl(@"MMMMy");
    self.cityLabel.text = [[f stringFromDate:now] uppercaseStringWithLocale:fr];

    CGFloat sz = 11.0 * MAX(0.8, self.curScale);
    UIFont *font = [UIFont fontWithName:@"Menlo" size:sz] ?: [UIFont systemFontOfSize:sz];
    UIFont *bold = [UIFont fontWithName:@"Menlo-Bold" size:sz] ?: font;
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineSpacing = 2.0 * MAX(0.8, self.curScale);
    NSDictionary *base = @{NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.85], NSParagraphStyleAttributeName: ps};
    NSString *hdr = MWWeekHeader(fw);
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] initWithString:hdr attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.5], NSParagraphStyleAttributeName: ps}];
    NSInteger cell = 0;
    for (NSInteger i = 0; i < lead; i++) { [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"   " attributes:base]]; cell++; }
    for (NSInteger d = 1; d <= nb; d++) {
        NSString *tok = [NSString stringWithFormat:@"%2ld", (long)d];
        NSDictionary *at = (d == today) ? @{NSFontAttributeName: bold, NSForegroundColorAttributeName: [UIColor colorWithRed:1.0 green:0.35 blue:0.3 alpha:1.0], NSParagraphStyleAttributeName: ps} : base;
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:tok attributes:at]];
        cell++;
        NSString *sep = (cell % 7 == 0) ? @"\n" : @" ";
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:sep attributes:base]];
    }
    self.bodyLabel.attributedText = out;
}

- (void)refreshMusic {
    if (!gMRGetInfo) { self.cityLabel.text = MWL(@"Musique"); self.condLabel.text = MWL(@"Indisponible"); return; }
    __weak MWWidgetView *ws = self;
    gMRGetInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        MWWidgetView *w = ws;
        if (!w) return;
        @try {
            if (![info isKindOfClass:[NSDictionary class]]) info = @{};
            NSString *t = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
            NSString *a = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
            NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            NSNumber *rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
            BOOL has = [t isKindOfClass:[NSString class]] && t.length;
            w.cityLabel.text = has ? t : MWL(@"Musique");
            w.condLabel.text = ([a isKindOfClass:[NSString class]] && a.length) ? a : (has ? @"" : MWL(@"Rien en lecture"));
            [w.playBtn setImage:MWGlyph(rate.doubleValue > 0.01 ? 2 : 1) forState:UIControlStateNormal];
            if ([art isKindOfClass:[NSData class]] && art.length) {
                if (art.length != w.artSig) { w.artSig = art.length; w.artView.image = [UIImage imageWithData:art]; }
            } else if (w.artSig) {
                w.artSig = 0;
                w.artView.image = nil;
            }
        } @catch (...) {}
    });
}

// contenu des widgets locaux
- (CAShapeLayer *)batteryIcon:(NSString *)kind cx:(double)cx cy:(double)cy {
    UIBezierPath *bp = [UIBezierPath bezierPath];
    if ([kind isEqualToString:@"pad"]) {
        [bp appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - 8, cy - 10, 16, 20) cornerRadius:2.5]];
        [bp appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(cx - 1, cy + 6.2, 2, 2)]];
    } else if ([kind isEqualToString:@"watch"]) {
        [bp appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - 6, cy - 7, 12, 14) cornerRadius:3.5]];
        [bp appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(cx - 3, cy - 11, 6, 4)]];
        [bp appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(cx - 3, cy + 7, 6, 4)]];
    } else if ([kind isEqualToString:@"head"]) {
        [bp appendPath:[UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy + 2) radius:8 startAngle:M_PI endAngle:(2.0 * M_PI) clockwise:YES]];
        [bp appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - 10, cy + 1, 4, 8) cornerRadius:1.5]];
        [bp appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx + 6, cy + 1, 4, 8) cornerRadius:1.5]];
    } else {
        [bp appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - 5.5, cy - 10, 11, 20) cornerRadius:3]];
    }
    CAShapeLayer *l = [CAShapeLayer layer];
    l.path = bp.CGPath;
    l.fillColor = [UIColor clearColor].CGColor;
    l.strokeColor = [UIColor colorWithWhite:0.15 alpha:0.9].CGColor;
    l.lineWidth = 1.5;
    return l;
}

// 1 appareil : un grand anneau + gros pourcentage. Plusieurs appareils connectes : une grille d'anneaux avec leurs icones.
- (void)showBatteryDevices:(NSArray *)devs {
    for (CALayer *l in [self.ringTrack.sublayers copy]) { if ([l.name isEqualToString:@"multi"]) [l removeFromSuperlayer]; }
    BOOL multi = devs.count > 1;
    for (CALayer *l in self.ringTrack.sublayers) { if ([l.name isEqualToString:@"phn"]) l.hidden = multi; }
    self.ringProgress.hidden = multi;
    self.tempLabel.hidden = multi;
    self.ringTrack.strokeColor = multi ? [UIColor clearColor].CGColor : [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    if (!multi) return;
    CALayer *box = [CALayer layer];
    box.name = @"multi";
    box.frame = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
    NSUInteger n = MIN(devs.count, (NSUInteger)4);
    NSUInteger rows = (n + 1) / 2;   // 1 ou 2 rangees d'anneaux
    double rad = rows == 1 ? 27.0 : 21.0;
    for (NSUInteger k = 0; k < n; k++) {
        NSDictionary *d = devs[k];
        double cx = 42.5 + (k % 2) * 85.0;
        if (n % 2 == 1 && k == n - 1) cx = 85.0;   // dernier appareil seul : centre
        double cy = rows == 1 ? 62.0 : 30.0 + (k / 2) * 74.0;   // une seule rangee : centree verticalement
        double lw = rows == 1 ? 6.0 : 5.0;
        double lv = [d[@"level"] doubleValue];
        BOOL chg = [d[@"chg"] boolValue];
        UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy) radius:rad startAngle:-M_PI_2 endAngle:(3.0 * M_PI_2) clockwise:YES];
        CAShapeLayer *tr = [CAShapeLayer layer];
        tr.path = arc.CGPath;
        tr.fillColor = [UIColor clearColor].CGColor;
        tr.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
        tr.lineWidth = lw;
        [box addSublayer:tr];
        CAShapeLayer *pr = [CAShapeLayer layer];
        pr.path = arc.CGPath;
        pr.fillColor = [UIColor clearColor].CGColor;
        pr.strokeColor = (chg ? MWRGB(0.30, 0.85, 0.39) : (lv <= 0.20 ? MWRGB(1.0, 0.27, 0.23) : MWRGB(0.20, 0.20, 0.22))).CGColor;
        pr.lineWidth = lw;
        pr.lineCap = kCALineCapRound;
        pr.strokeEnd = (CGFloat)MAX(0.0, MIN(1.0, lv));
        [box addSublayer:pr];
        [box addSublayer:[self batteryIcon:d[@"kind"] cx:cx cy:cy]];
        CATextLayer *tx = [CATextLayer layer];
        tx.string = [NSString stringWithFormat:@"%d%%", (int)lround(lv * 100.0)];
        tx.font = (__bridge CFTypeRef)@"HelveticaNeue-Bold";
        tx.fontSize = rows == 1 ? 16 : 13;
        tx.alignmentMode = kCAAlignmentCenter;
        tx.foregroundColor = [UIColor colorWithWhite:0.08 alpha:1.0].CGColor;
        tx.contentsScale = [UIScreen mainScreen].scale;
        tx.frame = CGRectMake(cx - 30, cy + rad + 5, 60, rows == 1 ? 21 : 17);
        [box addSublayer:tx];
    }
    [self.ringTrack addSublayer:box];
}

// Batterie facon iOS 18 : la disposition depend du nombre d'appareils et de la forme du widget, il ne reste jamais de case vide
- (void)drawBattery {
    NSArray *devs = self.batDevs;
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    if (!devs.count || W < 20.0 || H < 20.0) return;
    self.batSize = self.bounds.size;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *ol in [self.layer.sublayers copy]) { if ([ol.name isEqualToString:@"bat"]) [ol removeFromSuperlayer]; }
    BOOL light = NO;
    BOOL tinted = MWTintColors(self.tintIndex, NULL, NULL, &light);
    UIColor *ink = (tinted && light) ? [UIColor colorWithWhite:0.08 alpha:1.0] : [UIColor whiteColor];
    UIColor *green = MWRGB(0.19, 0.82, 0.35), *red = MWRGB(1.0, 0.27, 0.23);
    CALayer *box = [CALayer layer];
    box.name = @"bat";
    box.frame = self.bounds;
    box.zPosition = -5;   // au-dessus du fond, sous les boutons d'edition
    [self.layer addSublayer:box];

    NSUInteger n = MIN(devs.count, (NSUInteger)4);
    BOOL wide = (W > H * 1.8);
    void (^ring)(NSDictionary *, CGFloat, CGFloat, CGFloat) = ^(NSDictionary *d, CGFloat cx, CGFloat cy, CGFloat rs) {
        double lv = MAX(0.0, MIN(1.0, [d[@"level"] doubleValue]));
        CGFloat lw = rs * 0.11, r = rs / 2.0 - lw / 2.0;
        UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy) radius:r startAngle:-M_PI_2 endAngle:(3.0 * M_PI_2) clockwise:YES];
        CAShapeLayer *tr = [CAShapeLayer layer];
        tr.path = arc.CGPath;
        tr.fillColor = [UIColor clearColor].CGColor;
        tr.strokeColor = [ink colorWithAlphaComponent:0.2].CGColor;
        tr.lineWidth = lw;
        [box addSublayer:tr];
        CAShapeLayer *pr = [CAShapeLayer layer];
        pr.path = arc.CGPath;
        pr.fillColor = [UIColor clearColor].CGColor;
        pr.strokeColor = ((![d[@"chg"] boolValue] && lv <= 0.20) ? red : green).CGColor;
        pr.lineWidth = lw;
        pr.lineCap = kCALineCapRound;
        pr.strokeEnd = (CGFloat)lv;
        [box addSublayer:pr];
        CAShapeLayer *ic = [self batteryIcon:d[@"kind"] cx:0 cy:0];
        ic.strokeColor = ink.CGColor;
        ic.position = CGPointMake(cx, cy);
        ic.transform = CATransform3DMakeScale(rs * 0.40 / 20.0, rs * 0.40 / 20.0, 1.0);
        [box addSublayer:ic];
    };
    NSString *(^pct)(NSDictionary *) = ^NSString *(NSDictionary *d) { return [NSString stringWithFormat:@"%d%%", (int)lround([d[@"level"] doubleValue] * 100.0)]; };

    if (n == 1) {
        // un seul appareil : anneau en haut a gauche, gros pourcentage et nom en bas
        NSDictionary *d = devs[0];
        CGFloat side = MIN(W, H), pad = side * 0.09, rs = MIN(side * 0.40, 76.0);
        ring(d, pad + rs / 2.0, pad + rs / 2.0, rs);
        CGFloat nf = MAX(11.0, side * 0.085), pf = side * 0.27;
        [box addSublayer:MWBatText([d[@"name"] isKindOfClass:[NSString class]] ? d[@"name"] : @"", nf, NO, CGRectMake(pad, H - pad - nf * 1.3, W - 2.0 * pad, nf * 1.3), YES, [ink colorWithAlphaComponent:0.7])];
        [box addSublayer:MWBatText(pct(d), pf, YES, CGRectMake(pad, H - pad - nf * 1.3 - pf * 1.2, W - 2.0 * pad, pf * 1.2), YES, ink)];
    } else if (wide) {
        // widget large : les anneaux sont repartis sur toute la largeur
        CGFloat rs = MIN(H * 0.52, W / (CGFloat)n * 0.68), pf = rs * 0.24, lh = pf * 1.3;
        CGFloat top = (H - (rs * 1.06 + lh)) / 2.0;
        for (NSUInteger i = 0; i < n; i++) {
            CGFloat cx = W * ((CGFloat)i + 0.5) / (CGFloat)n;
            ring(devs[i], cx, top + rs / 2.0, rs);
            [box addSublayer:MWBatText(pct(devs[i]), pf, YES, CGRectMake(cx - rs, top + rs * 1.06, rs * 2.0, lh), NO, ink)];
        }
    } else if (n == 2) {
        CGFloat rs = MIN(W * 0.36, H * 0.50), pf = rs * 0.24, lh = pf * 1.3;
        CGFloat top = (H - (rs * 1.06 + lh)) / 2.0;
        for (NSUInteger i = 0; i < 2; i++) {
            CGFloat cx = W * (i == 0 ? 0.27 : 0.73);
            ring(devs[i], cx, top + rs / 2.0, rs);
            [box addSublayer:MWBatText(pct(devs[i]), pf, YES, CGRectMake(cx - rs, top + rs * 1.06, rs * 2.0, lh), NO, ink)];
        }
    } else {
        // 3 appareils : 2 en haut + 1 centre en bas ; 4 appareils : grille 2x2
        CGFloat gap = 6.0;
        CGFloat rs = MIN(W * 0.27, (H * 0.88 - gap) / 2.76), pf = rs * 0.24, lh = pf * 1.3;
        CGFloat rowH = rs * 1.06 + lh;
        CGFloat y0 = (H - (2.0 * rowH + gap)) / 2.0;
        for (NSUInteger i = 0; i < n; i++) {
            CGFloat cx = (n == 3 && i == 2) ? W * 0.5 : W * ((i % 2 == 0) ? 0.3 : 0.7);
            CGFloat top = y0 + (CGFloat)(i / 2) * (rowH + gap);
            ring(devs[i], cx, top + rs / 2.0, rs);
            [box addSublayer:MWBatText(pct(devs[i]), pf, YES, CGRectMake(cx - rs, top + rs * 1.06, rs * 2.0, lh), NO, ink)];
        }
    }
    [CATransaction commit];
}

- (void)refreshInfo {
    static NSMutableDictionary *stamp = nil;
    if (!stamp) stamp = [NSMutableDictionary dictionary];
    NSString *t = self.type;
    BOOL net = [t isEqualToString:@"actus"];
    double now = [NSDate timeIntervalSinceReferenceDate];
    if (now - [stamp[t] doubleValue] < (net ? 300.0 : 10.0)) return;
    stamp[t] = @(now);
    __weak MWWidgetView *ws = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        NSString *head = nil, *body = nil;
        @try { body = MWInfoBody(t, &head); } @catch (...) {}
        dispatch_async(dispatch_get_main_queue(), ^{
            MWWidgetView *sv = ws;
            if (!sv) return;
            if (head.length) sv.cityLabel.text = head;
            sv.bodyLabel.text = body.length ? body : MWL(@"Indisponible");
        });
    });
}

- (void)refresh {
    @try {
        NSDate *now = [NSDate date];
        NSLocale *fr = [NSLocale currentLocale];
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        f.locale = fr;
        if (MWIsClickType(self.type)) { [self refreshClick]; return; }
        if ([self.type isEqualToString:@"horloge"]) {
            f.dateFormat = MWTimeFormat();
            self.tempLabel.text = [f stringFromDate:now];
            f.dateFormat = MWDateTpl(@"EEEEdMMMM");
            self.condLabel.text = [f stringFromDate:now];
        } else if (MWIsInfoType(self.type)) {
            [self refreshInfo];
        } else if ([self.type hasPrefix:@"app:"]) {
            NSString *bid = [self.type substringFromIndex:4];
            CALayer *ic = nil, *bd = nil, *bt = nil;
            for (CALayer *l in self.ringTrack.sublayers) {
                if ([l.name isEqualToString:@"icon"]) ic = l;
                else if ([l.name isEqualToString:@"bdg"]) bd = l;
                else if ([l.name isEqualToString:@"bdgtxt"]) bt = l;
            }
            if (ic && !ic.contents) { UIImage *im = MWAppIcon(bid); if (im) ic.contents = (__bridge id)im.CGImage; }
            NSString *bg = MWAppBadge(bid);
            bd.hidden = (bg == nil);
            bt.hidden = (bg == nil);
            if (bg) ((CATextLayer *)bt).string = bg;
            self.condLabel.text = bg ? [NSString stringWithFormat:@"%@ %@", bg, MWL(@"notification(s)")] : MWL(@"Toucher pour ouvrir");
        } else if ([self.type isEqualToString:@"horlogeana"]) {
            NSDateComponents *c = [[NSCalendar currentCalendar] components:(NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond) fromDate:now];
            double sec = c.second, mn = c.minute + sec / 60.0, hr = (c.hour % 12) + mn / 60.0;
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            for (CALayer *l in self.ringTrack.sublayers) {
                if ([l.name isEqualToString:@"h"]) l.transform = CATransform3DMakeRotation(hr * M_PI / 6.0, 0, 0, 1);
                else if ([l.name isEqualToString:@"m"]) l.transform = CATransform3DMakeRotation(mn * M_PI / 30.0, 0, 0, 1);
                else if ([l.name isEqualToString:@"s"]) l.transform = CATransform3DMakeRotation(sec * M_PI / 30.0, 0, 0, 1);
            }
            [CATransaction commit];
        } else if ([self.type isEqualToString:@"date"]) {
            f.dateFormat = @"EEEE";
            self.cityLabel.text = [[f stringFromDate:now] uppercaseStringWithLocale:fr];
            if (self.tintIndex == 0) self.cityLabel.textColor = MWRGB(1.0, 0.23, 0.19);   // jour en rouge, comme le widget Calendrier d'iOS 18
            f.dateFormat = @"d";
            self.tempLabel.text = [f stringFromDate:now];
            f.dateFormat = MWDateTpl(@"MMMMy");
            self.condLabel.text = [f stringFromDate:now];
        } else if ([self.type isEqualToString:@"mois"]) {
            [self refreshMonth];
        } else if ([self.type isEqualToString:@"musique"]) {
            [self refreshMusic];
        } else if ([self.type isEqualToString:@"lune"]) {
            double days = [now timeIntervalSince1970] / 86400.0 - 10962.7597;
            double ph = fmod(days / 29.530588853, 1.0);
            if (ph < 0) ph += 1.0;
            NSArray *em = @[@"🌑", @"🌒", @"🌓", @"🌔", @"🌕", @"🌖", @"🌗", @"🌘"];
            self.iconLabel.text = em[((int)lround(ph * 8.0)) % 8];
            self.tempLabel.text = [NSString stringWithFormat:@"%d%%", (int)lround((1.0 - cos(2.0 * M_PI * ph)) / 2.0 * 100.0)];
            NSString *nm = (ph < 0.03 || ph > 0.97) ? MWL(@"Nouvelle lune") : (fabs(ph - 0.5) < 0.03 ? MWL(@"Pleine lune") : (ph < 0.5 ? MWL(@"Lune croissante") : MWL(@"Lune décroissante")));
            self.condLabel.text = nm;
        } else if ([self.type isEqualToString:@"decompte"]) {
            NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
            NSDateComponents *c = [cal components:NSCalendarUnitYear fromDate:now];
            c.year += 1; c.month = 1; c.day = 1; c.hour = 0; c.minute = 0;
            NSDate *target = [cal dateFromComponents:c];
            NSDateComponents *d = [cal components:NSCalendarUnitDay fromDate:now toDate:target options:0];
            self.tempLabel.text = [NSString stringWithFormat:@"%ld", (long)d.day];
            self.condLabel.text = d.day <= 1 ? MWL(@"jour restant") : MWL(@"jours restants");
        } else if ([self.type isEqualToString:@"batterie"]) {
            UIDevice *d = [UIDevice currentDevice];
            float lv = d.batteryLevel;
            float p = lv < 0 ? 0.0f : lv;
            BOOL chg = (d.batteryState == UIDeviceBatteryStateCharging || d.batteryState == UIDeviceBatteryStateFull);
            BOOL pad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
            NSMutableArray *devs = [NSMutableArray array];
            [devs addObject:@{@"kind": (pad ? @"pad" : @"phone"), @"level": @(p), @"chg": @(chg), @"name": (d.model ?: @"")}];
            for (NSDictionary *bt in MWBTDevices()) {
                BOOL watch = ([[bt[@"name"] lowercaseString] rangeOfString:@"watch"].location != NSNotFound);
                [devs addObject:@{@"kind": (watch ? @"watch" : @"head"), @"level": @([bt[@"level"] intValue] / 100.0), @"chg": @NO, @"name": (bt[@"name"] ?: @"")}];
            }
            self.batDevs = devs;
            [self drawBattery];
        } else if ([self.type isEqualToString:@"stockage"]) {
            NSDictionary *a = [[NSFileManager defaultManager] attributesOfFileSystemForPath:@"/var/mobile" error:nil];
            double total = [a[NSFileSystemSize] doubleValue];
            double freeB = [a[NSFileSystemFreeSize] doubleValue];
            if (total > 0) {
                double g = 1024.0 * 1024.0 * 1024.0;
                self.tempLabel.text = [NSString stringWithFormat:@"%.1f %@", freeB / g, MWL(@"Go")];
                self.condLabel.text = [NSString stringWithFormat:@"%@ %.0f %@", MWL(@"libres sur"), total / g, MWL(@"Go")];
                self.ringProgress.strokeEnd = (CGFloat)(1.0 - freeB / total);
            }
        } else if ([self.type isEqualToString:@"memoire"]) {
            double total = (double)[NSProcessInfo processInfo].physicalMemory;
            double freeB = (double)MWFreeRAM();
            if (total > 0) {
                double m = 1024.0 * 1024.0;
                self.tempLabel.text = [NSString stringWithFormat:@"%.0f %@", freeB / m, MWL(@"Mo")];
                self.condLabel.text = [NSString stringWithFormat:@"%@ %.0f %@", MWL(@"libres sur"), total / m, MWL(@"Mo")];
                self.ringProgress.strokeEnd = (CGFloat)MAX(0.0, MIN(1.0, 1.0 - freeB / total));
            }
        }
    } @catch (...) {}
}

static BOOL MWIsWeatherType(NSString *t) { return [t isEqualToString:@"meteo"] || [t isEqualToString:@"previsions"]; }

// premier remplissage d'un widget
- (void)prime {
    if (MWIsWeatherType(self.type)) {
        @try {
            NSDictionary *c = [NSDictionary dictionaryWithContentsOfFile:kMWCache];
            if ([c isKindOfClass:[NSDictionary class]] && c[@"temp"]) [self applyInfo:c stale:YES];
        } @catch (...) {}
        MWFetch(0, nil);
    } else if ([self.type isEqualToString:@"photo"]) {
        [self applyPhoto];
    } else {
        [self refresh];
    }
}

// change la couleur du widget (0 = couleur d'origine)
- (void)styleClock {
    if (!self.ringTrack || ![self.type isEqualToString:@"horlogeana"]) return;
    BOOL light = NO;
    BOOL t = MWTintColors(self.tintIndex, NULL, NULL, &light);
    UIColor *ink = !t ? [UIColor colorWithWhite:0.1 alpha:1.0] : (light ? [UIColor colorWithWhite:0.08 alpha:1.0] : [UIColor whiteColor]);
    UIColor *sec = (self.tintIndex == 4 || self.tintIndex == 5) ? [UIColor whiteColor] : MWRGB(1.0, 0.58, 0.0);
    for (CALayer *l in self.ringTrack.sublayers) {
        NSString *n = l.name;
        if ([n isEqualToString:@"num"]) ((CATextLayer *)l).foregroundColor = ink.CGColor;
        else if ([n isEqualToString:@"tick"]) ((CAShapeLayer *)l).strokeColor = [ink colorWithAlphaComponent:0.45].CGColor;
        else if ([n isEqualToString:@"tickh"]) ((CAShapeLayer *)l).strokeColor = ink.CGColor;
        else if ([n isEqualToString:@"h"] || [n isEqualToString:@"m"]) ((CAShapeLayer *)l).fillColor = ink.CGColor;
        else if ([n isEqualToString:@"s"] || [n isEqualToString:@"dot"]) ((CAShapeLayer *)l).fillColor = sec.CGColor;
    }
}

- (void)applyTint:(NSInteger)idx {
    self.tintIndex = (idx >= 1 && idx <= kMWTintCount) ? idx : 0;
    UIColor *a = nil, *b = nil;
    BOOL light = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (MWTintColors(self.tintIndex, &a, &b, &light)) {
        self.grad.colors = @[(id)a.CGColor, (id)b.CGColor];
        UIColor *ink = light ? [UIColor colorWithWhite:0.08 alpha:1.0] : [UIColor whiteColor];
        self.cityLabel.textColor = ink;
        self.tempLabel.textColor = ink;
        self.iconLabel.textColor = ink;
        self.condLabel.textColor = [ink colorWithAlphaComponent:0.9];
        self.hiloLabel.textColor = [ink colorWithAlphaComponent:0.9];
        self.statusLabel.textColor = [ink colorWithAlphaComponent:0.7];
        self.bodyLabel.textColor = [ink colorWithAlphaComponent:0.9];
    } else {
        if (self.natA && self.natB) self.grad.colors = @[(id)self.natA.CGColor, (id)self.natB.CGColor];
        if (self.natText.count == 7) {
            self.cityLabel.textColor = self.natText[0];
            self.tempLabel.textColor = self.natText[1];
            self.iconLabel.textColor = self.natText[2];
            self.condLabel.textColor = self.natText[3];
            self.hiloLabel.textColor = self.natText[4];
            self.statusLabel.textColor = self.natText[5];
            self.bodyLabel.textColor = self.natText[6];
        }
    }
    [self styleClock];
    [CATransaction commit];
    [self refresh];
}

// Portrait et paysage ont chacun leur mise en page : on memorise celle qu'on quitte et on reprend celle de la nouvelle orientation.
// Si l'orientation n'a pas encore de mise en page, le widget garde la courante (elle sera recadree dans la grille).
- (void)switchLandscape:(BOOL)land {
    if (land == self.curLand) return;
    NSDictionary *cur = @{@"col": @(self.col), @"row": @(self.row), @"up": @(self.up), @"down": @(self.down), @"left": @(self.left), @"right": @(self.right)};
    if (self.curLand) self.layL = cur; else self.layP = cur;
    NSDictionary *n = land ? self.layL : self.layP;
    if ([n isKindOfClass:[NSDictionary class]] && n[@"col"] && n[@"row"]) {
        self.col = MAX(0, [n[@"col"] integerValue]);
        self.row = MAX(0, [n[@"row"] integerValue]);
        self.up = MAX(0, MIN(2, [n[@"up"] integerValue]));
        self.down = MAX(0, MIN(2, [n[@"down"] integerValue]));
        self.left = MAX(0, MIN(2, [n[@"left"] integerValue]));
        self.right = MAX(0, MIN(2, [n[@"right"] integerValue]));
    }
    self.curLand = land;
}

- (void)setEditing:(BOOL)e {
    self.colorButton.hidden = !e || [self.type isEqualToString:@"photo"];
    self.delButton.hidden = !e;
    self.handleBR.hidden = !e;
    self.handleTL.hidden = !e;
    for (UIView *cv in self.clickViews) { if ([cv isKindOfClass:[UIControl class]]) cv.userInteractionEnabled = !e; }   // en edition on deplace, on ne clique pas
    [self.layer removeAnimationForKey:@"mwwiggle"];
    if (e) {
        CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
        a.values = @[@(-0.016), @(0.016), @(-0.016)];
        a.duration = 0.26;
        a.repeatCount = HUGE_VALF;
        a.timeOffset = (arc4random() % 100) / 100.0 * 0.26;
        [self.layer addAnimation:a forKey:@"mwwiggle"];
    }
}

@end

// ---------- outils ----------
#define MWCLAMP(x, a, b) MAX((a), MIN((b), (x)))

static void MWEachWidget(void (^blk)(MWWidgetView *w)) {
    for (NSNumber *k in [gPages allKeys]) {
        MWPage *pg = gPages[k];
        for (MWWidgetView *w in [pg.widgets copy]) blk(w);
    }
}

// ---------- telechargement meteo (3 adresses essayees l'une apres l'autre) ----------
static void MWFetch(NSUInteger idx, NSString *lastErr) {
    if (!gPlaceReady) return;
    NSArray *urls = @[
        [NSString stringWithFormat:@"https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current_weather=true&daily=weathercode,temperature_2m_max,temperature_2m_min&timezone=auto", gLat, gLon],
        [NSString stringWithFormat:@"http://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current_weather=true&daily=weathercode,temperature_2m_max,temperature_2m_min&timezone=auto", gLat, gLon],
        [NSString stringWithFormat:@"http://wttr.in/%.4f,%.4f?format=j1", gLat, gLon]
    ];
    if (idx >= urls.count) {
        MWLog([NSString stringWithFormat:@"echec total: %@", lastErr]);
        dispatch_async(dispatch_get_main_queue(), ^{
            MWEachWidget(^(MWWidgetView *w) {
                if (MWIsWeatherType(w.type)) [w showStatus:[NSString stringWithFormat:@"%@ (%@)", MWL(@"Météo indisponible"), lastErr ?: @"?"]];
            });
        });
        return;
    }
    @try {
        NSURL *u = [NSURL URLWithString:urls[idx]];
        NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15.0];
        [[[NSURLSession sharedSession] dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            NSDictionary *info = (d && !e) ? MWParse(d) : nil;
            if (info) {
                MWLog([NSString stringWithFormat:@"meteo OK via adresse %lu : %@", (unsigned long)idx, info[@"temp"]]);
                @try {
                    [[NSFileManager defaultManager] createDirectoryAtPath:kMWDir withIntermediateDirectories:YES attributes:nil error:nil];
                    [info writeToFile:kMWCache atomically:YES];
                } @catch (...) {}
                dispatch_async(dispatch_get_main_queue(), ^{
                    MWEachWidget(^(MWWidgetView *w) { if (MWIsWeatherType(w.type)) [w applyInfo:info stale:NO]; });
                });
            } else {
                NSString *err = e ? [NSString stringWithFormat:@"%ld", (long)e.code] : @"donnees";
                MWLog([NSString stringWithFormat:@"adresse %lu echec: %@", (unsigned long)idx, e ? e.localizedDescription : @"reponse illisible"]);
                MWFetch(idx + 1, err);
            }
        }] resume];
    } @catch (NSException *ex) {
        MWFetch(idx + 1, @"exc");
    }
}

// ---------- grille d'icones ----------
static NSInteger MWCols(UIView *lv) {
    @try {
        if ([lv respondsToSelector:@selector(iconColumnsForCurrentOrientation)]) {
            NSInteger c = (NSInteger)((NSUInteger (*)(id, SEL))objc_msgSend)(lv, @selector(iconColumnsForCurrentOrientation));
            if (c >= 3 && c <= 8) return c;   // la vraie grille de SpringBoard : portrait ou paysage
        }
    } @catch (...) {}
    return lv.bounds.size.width > 900.0 ? 5 : 4;
}
static CGFloat MWCellW(UIView *lv) { return lv.bounds.size.width / (CGFloat)MWCols(lv); }
// iPad : 4 colonnes x 5 lignes en portrait, 5 x 4 en paysage
static NSInteger MWMaxRows(UIView *lv) {
    @try {
        if ([lv respondsToSelector:@selector(iconRowsForCurrentOrientation)]) {
            NSInteger r = (NSInteger)((NSUInteger (*)(id, SEL))objc_msgSend)(lv, @selector(iconRowsForCurrentOrientation));
            if (r >= 3 && r <= 8) return r;
        }
    } @catch (...) {}
    return MWCols(lv) == 5 ? 4 : 5;
}

// haut de la 1re ligne d'icones et hauteur d'une ligne : lus sur la vraie grille d'icones si possible
static void MWRowGeometry(UIView *lv, CGFloat *top0, CGFloat *ch) {
    *top0 = kMWTop;
    *ch = MWCellW(lv) * 0.8;
    @try {
        if ([lv respondsToSelector:@selector(originForIconAtIndex:)]) {
            gBypass = YES;
            CGPoint p0 = [(SBIconListView *)lv originForIconAtIndex:0];
            CGPoint pr = [(SBIconListView *)lv originForIconAtIndex:(NSUInteger)MWCols(lv)];
            gBypass = NO;
            CGFloat d = pr.y - p0.y;
            if (d > 80.0 && d < 400.0) { *ch = d; *top0 = p0.y; }
        }
    } @catch (...) {}
    gBypass = NO;
}

static MWPage *MWPageOf(UIView *lv) {
    for (MWPage *pg in [gPages allValues]) { if (pg.host == lv) return pg; }
    return nil;
}

// cases voulues par un widget (positions enregistrees), recadrees dans la grille
static void MWRawFoot(MWWidgetView *w, NSInteger cols, NSInteger rows, NSInteger *c0, NSInteger *r0, NSInteger *c1, NSInteger *r1) {
    // la taille est gardee ; si la position sort de la grille (rotation), le widget est decale pour rentrer
    NSInteger wd = MAX(1, MIN(cols, w.left + w.right + 1)), ht = MAX(1, MIN(rows, w.up + w.down + 1));
    NSInteger a = MAX(0, MIN(cols - wd, w.col - w.left)), b = MAX(0, MIN(rows - ht, w.row - w.up));
    *c0 = a;
    *c1 = a + wd - 1;
    *r0 = b;
    *r1 = b + ht - 1;
}

// orientation de la grille : paysage = plus de colonnes que de lignes (5x4), portrait = 4x5
static void MWSyncPage(MWPage *pg, NSInteger cols, NSInteger rows) {
    BOOL land = (cols > rows);
    for (MWWidgetView *w in pg.widgets) [w switchLandscape:land];
}

// signature de la grille d'une page : colonnes/lignes + position et taille de chaque widget
static NSUInteger MWFitKey(MWPage *pg, NSInteger cols, NSInteger rows) {
    MWSyncPage(pg, cols, rows);   // avant de lire les positions : on est dans la bonne mise en page
    NSUInteger h = (NSUInteger)(cols * 31 + rows) + 7;
    for (MWWidgetView *w in pg.widgets) {
        h = h * 131 + (NSUInteger)(w.col + 10);
        h = h * 131 + (NSUInteger)(w.row + 10);
        h = h * 131 + (NSUInteger)(w.up + 10);
        h = h * 131 + (NSUInteger)(w.down + 10);
        h = h * 131 + (NSUInteger)(w.left + 10);
        h = h * 131 + (NSUInteger)(w.right + 10);
    }
    return h;
}

// Rotation : la grille change (5x4 en paysage, 4x5 en portrait). Les positions enregistrees ne sont jamais modifiees,
// mais si deux widgets se chevauchent dans la grille actuelle, le suivant est place sur la 1re zone libre de meme taille.
static void MWResolveFit(MWPage *pg, NSInteger cols, NSInteger rows) {
    NSMutableDictionary *fit = [NSMutableDictionary dictionary];
    NSInteger total = cols * rows;
    if (total <= 0 || total > 64) { pg.fit = nil; return; }
    BOOL occ[64];
    for (NSInteger k = 0; k < 64; k++) occ[k] = NO;
    for (MWWidgetView *w in pg.widgets) {
        NSInteger c0, r0, c1, r1;
        MWRawFoot(w, cols, rows, &c0, &r0, &c1, &r1);
        NSInteger ww = c1 - c0 + 1, hh = r1 - r0 + 1;
        BOOL ok = YES;
        for (NSInteger r = r0; r <= r1 && ok; r++) for (NSInteger c = c0; c <= c1; c++) if (occ[r * cols + c]) { ok = NO; break; }
        if (!ok) {
            BOOL found = NO;
            for (NSInteger tryW = ww, tryH = hh; !found; ) {
                for (NSInteger r = 0; r + tryH <= rows && !found; r++) {
                    for (NSInteger c = 0; c + tryW <= cols && !found; c++) {
                        BOOL free = YES;
                        for (NSInteger rr = r; rr < r + tryH && free; rr++) for (NSInteger cc = c; cc < c + tryW; cc++) if (occ[rr * cols + cc]) { free = NO; break; }
                        if (free) { c0 = c; r0 = r; c1 = c + tryW - 1; r1 = r + tryH - 1; found = YES; }
                    }
                }
                if (found || (tryW == 1 && tryH == 1)) break;
                tryW = 1; tryH = 1;   // plus de place pour la taille voulue : on le reduit a une case
            }
            if (!found) MWRawFoot(w, cols, rows, &c0, &r0, &c1, &r1);   // grille pleine : on garde la position d'origine
        }
        for (NSInteger r = r0; r <= r1; r++) for (NSInteger c = c0; c <= c1; c++) occ[r * cols + c] = YES;
        fit[[NSValue valueWithNonretainedObject:w]] = @[@(c0), @(r0), @(c1), @(r1)];
    }
    pg.fit = fit;
}

// cases occupees par un widget dans la grille ACTUELLE : colonnes c0..c1, lignes r0..r1
static void MWFoot(MWWidgetView *w, UIView *lv, NSInteger *c0, NSInteger *r0, NSInteger *c1, NSInteger *r1) {
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    MWPage *pg = w.page;
    if (pg && pg.host == lv) {
        NSUInteger key = MWFitKey(pg, cols, rows);
        if (!pg.fit || pg.fitKey != key) { MWResolveFit(pg, cols, rows); pg.fitKey = key; }
        NSArray *f = pg.fit[[NSValue valueWithNonretainedObject:w]];
        if (f.count == 4) {
            *c0 = [f[0] integerValue]; *r0 = [f[1] integerValue]; *c1 = [f[2] integerValue]; *r1 = [f[3] integerValue];
            return;
        }
    }
    MWRawFoot(w, cols, rows, c0, r0, c1, r1);
}

// signature complete d'une page (grille + taille reelle de la liste) : change a la rotation ou quand un widget bouge
static NSUInteger MWPageSig(MWPage *pg, UIView *lv) {
    NSUInteger h = MWFitKey(pg, MWCols(lv), MWMaxRows(lv));
    h = h * 131 + (NSUInteger)lround(lv.bounds.size.width);
    h = h * 131 + (NSUInteger)lround(lv.bounds.size.height);
    CGFloat top0 = 0, ch = 0;
    MWRowGeometry(lv, &top0, &ch);   // si SpringBoard change la grille (rotation, respring), les widgets suivent
    h = h * 131 + (NSUInteger)lround(top0);
    h = h * 131 + (NSUInteger)lround(ch);
    return h;
}

// le rectangle de cases est-il dans la grille et libre (sans autre widget de la page) ?
static BOOL MWRectFree(MWPage *pg, MWWidgetView *me, NSInteger c0, NSInteger r0, NSInteger c1, NSInteger r1) {
    UIView *lv = pg.host;
    if (!lv) return NO;
    if (c0 < 0 || r0 < 0 || c1 >= MWCols(lv) || r1 >= MWMaxRows(lv)) return NO;
    for (MWWidgetView *o in pg.widgets) {
        if (o == me) continue;
        NSInteger a0, b0, a1, b1;
        MWFoot(o, lv, &a0, &b0, &a1, &b1);
        if (c0 <= a1 && a0 <= c1 && r0 <= b1 && b0 <= r1) return NO;
    }
    return YES;
}

// ou va l'icone numero i : i-eme case libre ; les icones en trop (page pleine) vont sur les cases des widgets
static NSUInteger MWMappedIndex(MWPage *pg, NSUInteger i) {
    UIView *lv = pg.host;
    if (!lv) return i;
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    NSInteger total = cols * rows;
    if (total <= 0 || total > 64 || !pg.widgets.count) return i;
    BOOL occ[64];
    for (NSInteger k = 0; k < 64; k++) occ[k] = NO;
    for (MWWidgetView *w in pg.widgets) {
        NSInteger c0, r0, c1, r1;
        MWFoot(w, lv, &c0, &r0, &c1, &r1);
        for (NSInteger r = r0; r <= r1; r++) {
            for (NSInteger c = c0; c <= c1; c++) occ[r * cols + c] = YES;
        }
    }
    NSUInteger freeSeen = 0;
    for (NSInteger c = 0; c < total; c++) {
        if (occ[c]) continue;
        if (freeSeen == i) return (NSUInteger)c;
        freeSeen++;
    }
    NSUInteger extra = i - freeSeen, seen = 0;
    for (NSInteger c = 0; c < total; c++) {
        if (!occ[c]) continue;
        if (seen == extra) return (NSUInteger)c;
        seen++;
    }
    return i;
}

static void MWRelayoutIcons(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv || !gPushAPI) return;
    static BOOL busy = NO;
    if (busy) return;
    busy = YES;
    @try {
        if ([lv respondsToSelector:@selector(layoutIconsNow)]) {
            [UIView animateWithDuration:0.25 animations:^{ [(SBIconListView *)lv layoutIconsNow]; }];
        } else {
            [lv setNeedsLayout];
        }
    } @catch (...) {}
    busy = NO;
}

// le widget remplit ses cases en gardant une marge : il ne touche jamais une icone
static void MWLayout(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv || !pg.widgets.count) return;
    if (lv.bounds.size.width < 50.0) return;   // liste de taille nulle : les widgets s'ecrasent, on ne place rien
    CGFloat cw = MWCellW(lv), ch = 0, top0 = 0;
    MWRowGeometry(lv, &top0, &ch);
    for (MWWidgetView *v in pg.widgets) {
        NSInteger c0, r0, c1, r1;
        MWFoot(v, lv, &c0, &r0, &c1, &r1);
        CGFloat x = c0 * cw + kMWInsetX;
        CGFloat y = top0 - kMWUpOff + r0 * ch;
        CGFloat w = (c1 - c0 + 1) * cw - 2.0 * kMWInsetX;
        CGFloat h = (r1 - r0 + 1) * ch - (kMWDownOff - kMWUpOff);
        CGRect b = CGRectMake(0, 0, MAX(130.0, w), MAX(120.0, h));
        if (!CGRectEqualToRect(v.bounds, b)) v.bounds = b;
        CGPoint c = CGPointMake(x + b.size.width / 2.0, y + b.size.height / 2.0);
        if (!CGPointEqualToPoint(v.center, c)) v.center = c;
    }
}

// ---------- sauvegarde ----------
static void MWSaveAll(void) {
    @try {
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *d in gSaved) {
            if (!gPages[@([d[@"page"] integerValue])]) [out addObject:d];   // pages pas encore affichees : on garde
        }
        for (NSNumber *k in [gPages allKeys]) {
            MWPage *pg = gPages[k];
            for (MWWidgetView *w in pg.widgets) {
                NSDictionary *cur = @{@"col": @(w.col), @"row": @(w.row), @"up": @(w.up), @"down": @(w.down), @"left": @(w.left), @"right": @(w.right)};
                NSDictionary *lp = w.curLand ? (w.layP ?: cur) : cur;   // base = portrait
                NSDictionary *ll = w.curLand ? cur : w.layL;            // "land" = paysage
                NSMutableDictionary *dd = [NSMutableDictionary dictionaryWithDictionary:@{@"page": k, @"type": w.type, @"col": lp[@"col"], @"row": lp[@"row"],
                                 @"up": lp[@"up"], @"down": lp[@"down"], @"left": lp[@"left"], @"right": lp[@"right"]}];
                if (ll) dd[@"land"] = ll;
                if (w.photoPath.length) dd[@"photo"] = w.photoPath;
                if (w.tintIndex > 0) dd[@"tint"] = @(w.tintIndex);
                [out addObject:dd];
            }
        }
        gSaved = out;
        [[NSFileManager defaultManager] createDirectoryAtPath:kMWDir withIntermediateDirectories:YES attributes:nil error:nil];
        [out writeToFile:kMWTypesPath atomically:YES];
    } @catch (...) {}
}

// accepte les anciens formats (liste de noms, « span » en hauteur, pas de page = page 0)
static NSMutableArray *MWLoadSaved(void) {
    NSMutableArray *ok = [NSMutableArray array];
    @try {
        NSArray *a = [NSArray arrayWithContentsOfFile:kMWTypesPath];
        if ([a isKindOfClass:[NSArray class]]) {
            NSMutableDictionary *perPage = [NSMutableDictionary dictionary];
            for (id e in a) {
                NSString *t = nil, *photo = nil;
                NSDictionary *land = nil;
                NSInteger page = 0, col = 0, row = 0, up = 0, down = 0, left = 0, right = 0, tint = 0;
                if ([e isKindOfClass:[NSString class]]) { t = e; col = (NSInteger)ok.count; }
                else if ([e isKindOfClass:[NSDictionary class]]) {
                    t = e[@"type"];
                    if (e[@"page"]) page = [e[@"page"] integerValue];
                    if (e[@"col"]) col = [e[@"col"] integerValue];
                    if (e[@"row"]) row = [e[@"row"] integerValue];
                    if (e[@"span"]) down = MAX(0, [e[@"span"] integerValue] - 1);
                    if (e[@"up"]) up = [e[@"up"] integerValue];
                    if (e[@"down"]) down = [e[@"down"] integerValue];
                    if (e[@"left"]) left = [e[@"left"] integerValue];
                    if (e[@"right"]) right = [e[@"right"] integerValue];
                    if ([e[@"photo"] isKindOfClass:[NSString class]]) photo = e[@"photo"];
                    if (e[@"tint"]) tint = [e[@"tint"] integerValue];
                    if ([e[@"land"] isKindOfClass:[NSDictionary class]]) land = e[@"land"];
                }
                if ([t isKindOfClass:[NSString class]] && [t isEqualToString:@"horloge"]) t = @"horlogeana";   // l'ancienne horloge numerique devient l'horloge unique
                if (![t isKindOfClass:[NSString class]] || ![MWAllTypes() containsObject:t]) continue;
                NSMutableArray *seen = perPage[@(page)];
                if (!seen) { seen = [NSMutableArray array]; perPage[@(page)] = seen; }
                if (([seen containsObject:t] && ![t isEqualToString:@"photo"]) || seen.count >= kMWMax) continue;
                [seen addObject:t];
                NSMutableDictionary *nd = [NSMutableDictionary dictionaryWithDictionary:@{@"page": @(page), @"type": t, @"col": @(col), @"row": @(row), @"up": @(up), @"down": @(down), @"left": @(left), @"right": @(right)}];
                if (photo) nd[@"photo"] = photo;
                if (tint > 0) nd[@"tint"] = @(tint);
                if (land) nd[@"land"] = land;
                [ok addObject:nd];
            }
            return ok;   // peut etre vide : l'utilisateur a tout supprime
        }
    } @catch (...) {}
    [ok addObject:@{@"page": @0, @"type": @"meteo", @"col": @0, @"row": @0, @"up": @0, @"down": @0, @"left": @0, @"right": @0}];   // premiere utilisation
    return ok;
}

// ---------- edition ----------
static void MWSetEditing(BOOL e) {
    if (gEditing == e) return;
    gEditing = e;
    for (MWPage *pg in [gPages allValues]) {
        for (MWWidgetView *w in pg.widgets) [w setEditing:e];
        pg.plusButton.hidden = !e;
        if (e && pg.host && pg.plusButton) [pg.host bringSubviewToFront:pg.plusButton];
    }
    if (!e && gPicker) { [gPicker removeFromSuperview]; gPicker = nil; }
    if (!e) MWDismissColors();
    if (!e) MWDismissGallery();
}

static void MWEnterEditing(void) {
    if (gSBEditAPI) [[%c(SBIconController) sharedInstance] setIsEditing:YES];
    else MWSetEditing(YES);
}

static void MWExitEditing(void) {
    if (gSBEditAPI) [[%c(SBIconController) sharedInstance] setIsEditing:NO];
    else MWSetEditing(NO);
}

static void MWScrollLock(BOOL lock, UIView *lv) {
    if (lock) {
        for (UIView *v = lv.superview; v; v = v.superview) {
            if ([v isKindOfClass:[UIScrollView class]]) {
                gLockedScroll = (UIScrollView *)v;
                gLockedScroll.scrollEnabled = NO;
                break;
            }
        }
    } else {
        UIScrollView *s = gLockedScroll;
        if (s) s.scrollEnabled = YES;
        gLockedScroll = nil;
    }
}

static NSString *gPickType = nil;            // widget en cours de choix (ecran de details)
static UIScrollView *gPickScroll = nil;
static UIPageControl *gPickDots = nil;
static UIButton *gPickAdd = nil;
static BOOL gPickOK[3];                      // la taille est-elle possible sur cette page ?
static const NSInteger kMWSizeR[3] = {0, 1, 1};   // petit 1x1, moyen 2x1, grand 2x2 (cases en plus a droite / en bas)
static const NSInteger kMWSizeD[3] = {0, 0, 1};

static void MWDismissPicker(void) {
    [gPicker removeFromSuperview];
    gPicker = nil;
    gPickType = nil;
    gPickScroll = nil;
    gPickDots = nil;
    gPickAdd = nil;
}

// premiere place libre pour un widget qui couvre (nr + 1) colonnes et (nd + 1) lignes
static BOOL MWFindSpot(MWPage *pg, NSInteger nr, NSInteger nd, NSInteger *oc, NSInteger *orow) {
    UIView *lv = pg.host;
    if (!lv) return NO;
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    for (NSInteger r = 0; r + nd < rows; r++) {
        for (NSInteger c = 0; c + nr < cols; c++) {
            if (MWRectFree(pg, nil, c, r, c + nr, r + nd)) { *oc = c; *orow = r; return YES; }
        }
    }
    return NO;
}

static BOOL MWTypeOnPage(MWPage *pg, NSString *type) {
    if ([type isEqualToString:@"photo"]) return NO;   // plusieurs photos permises
    for (MWWidgetView *w in pg.widgets) { if ([w.type isEqualToString:type]) return YES; }
    return NO;
}

static BOOL MWAddTypeSized(MWPage *pg, NSString *type, NSInteger nr, NSInteger nd) {
    UIView *lv = pg.host;
    if (!lv || pg.widgets.count >= kMWMax) return NO;
    if (MWTypeOnPage(pg, type)) return NO;
    NSInteger fc = -1, fr = -1;
    if (!MWFindSpot(pg, nr, nd, &fc, &fr)) return NO;
    MWWidgetView *nw = [[MWWidgetView alloc] initWithType:type col:fc row:fr up:0 down:nd left:0 right:nr];
    nw.page = pg;
    nw.curLand = (MWCols(lv) > MWMaxRows(lv));   // il est cree dans l'orientation actuelle
    [pg.widgets addObject:nw];
    [lv addSubview:nw];
    [nw setEditing:gEditing];
    MWLayout(pg);
    [nw prime];
    MWSaveAll();
    MWRelayoutIcons(pg);
    MWLog([NSString stringWithFormat:@"widget ajoute: %@ (page %ld, col %ld, ligne %ld, taille %ldx%ld)", type, (long)pg.index, (long)fc, (long)fr, (long)(nr + 1), (long)(nd + 1)]);
    return YES;
}

static void MWAddType(MWPage *pg, NSString *type) {
    MWAddTypeSized(pg, type, 0, 0);
}

static void MWRemove(MWWidgetView *w) {
    MWPage *pg = w.page;
    [pg.widgets removeObject:w];
    MWSaveAll();
    [UIView animateWithDuration:0.2 animations:^{
        w.alpha = 0.0;
        w.transform = CGAffineTransformMakeScale(0.6, 0.6);
    } completion:^(BOOL f) {
        [w removeFromSuperview];
    }];
    if (pg) MWRelayoutIcons(pg);
    MWLog([NSString stringWithFormat:@"widget supprime: %@", w.type]);
}

// galerie « Widgets » facon iOS 18 (bouton + du mode edition) :
//  1) la liste des widgets  2) l'apercu du widget avec ses tailles (on glisse pour changer)  puis « Ajouter le widget »
static NSInteger MWPickPageNow(void) {
    if (!gPickScroll || gPickScroll.bounds.size.width < 1.0) return 0;
    NSInteger i = (NSInteger)lround(gPickScroll.contentOffset.x / gPickScroll.bounds.size.width);
    return MAX(0, MIN(2, i));
}

static void MWPickUpdate(void) {
    NSInteger i = MWPickPageNow();
    gPickDots.currentPage = i;
    gPickAdd.enabled = gPickOK[i];
    gPickAdd.alpha = gPickOK[i] ? 1.0 : 0.4;
}

static UIButton *MWRoundButton(NSString *title, CGRect f, SEL sel) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = f;
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
    b.layer.cornerRadius = f.size.height / 2.0;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:26];
    [b addTarget:gMgr action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

static void MWBuildPicker(MWPage *pg, NSString *type) {
    UIView *lv = pg.host;
    if (!lv) return;
    MWDismissPicker();
    gPickerPage = pg;
    gPickType = type;
    UIViewAutoresizing flex = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIColor *blue = [UIColor colorWithRed:0.35 green:0.67 blue:1.0 alpha:1.0];

    UIView *dim = [[UIView alloc] initWithFrame:lv.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    dim.autoresizingMask = flex;
    UIButton *bg = [UIButton buttonWithType:UIButtonTypeCustom];
    bg.frame = dim.bounds;
    bg.autoresizingMask = flex;
    [bg addTarget:gMgr action:@selector(dismissPicker) forControlEvents:UIControlEventTouchUpInside];
    [dim addSubview:bg];

    CGFloat pw = MIN(340.0, lv.bounds.size.width - 40.0);
    CGFloat cellW = MIN(150.0, (pw - 60.0) / 2.0), cellH = cellW * 0.93;
    CGFloat areaH = 2.0 * cellH + 8.0;
    NSArray *types = MWAllTypes();
    CGFloat listH = 56.0 + (gPushAPI ? 32.0 + 52.0 : 0.0) + 32.0 + types.count * 52.0 + ([[types lastObject] hasPrefix:@"app:"] ? 32.0 : 0.0) + 12.0;
    CGFloat detailH = 52.0 + areaH + 34.0 + 26.0 + 72.0;
    CGFloat ph = type ? detailH : MIN(MAX(260.0, lv.bounds.size.height - 120.0), listH);

    UIVisualEffectView *panel = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    panel.frame = CGRectMake(0, 0, pw, ph);
    panel.center = CGPointMake(CGRectGetMidX(lv.bounds), CGRectGetMidY(lv.bounds));
    panel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    panel.layer.cornerRadius = 28.0;
    panel.clipsToBounds = YES;
    UIView *tint = [[UIView alloc] initWithFrame:panel.bounds];
    tint.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.35];
    tint.autoresizingMask = flex;
    [panel.contentView addSubview:tint];
    [dim addSubview:panel];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(56, 14, pw - 112, 30)];
    title.text = type ? MWTypeTitle(type) : MWL(@"Widgets");
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:type ? 19 : 22];
    title.textAlignment = NSTextAlignmentCenter;
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.7;
    [panel.contentView addSubview:title];
    [panel.contentView addSubview:MWRoundButton(@"\u00D7", CGRectMake(pw - 48, 10, 36, 36), @selector(dismissPicker))];

    if (type) {
        // ----- ecran 2 : apercu + tailles -----
        [panel.contentView addSubview:MWRoundButton(@"\u2039", CGRectMake(12, 10, 36, 36), @selector(pickBack))];
        BOOL dup = MWTypeOnPage(pg, type) || pg.widgets.count >= kMWMax;
        NSArray *names = @[MWL(@"Petit"), MWL(@"Moyen"), MWL(@"Grand")];
        NSArray *dims = @[@"1\u00D71", @"2\u00D71", @"2\u00D72"];
        NSInteger first = -1;
        for (NSInteger i = 0; i < 3; i++) {
            NSInteger c, r;
            gPickOK[i] = !dup && MWFindSpot(pg, kMWSizeR[i], kMWSizeD[i], &c, &r);
            if (gPickOK[i] && first < 0) first = i;
        }
        UIScrollView *sc = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 52, pw, areaH + 34.0)];
        sc.pagingEnabled = YES;
        sc.showsHorizontalScrollIndicator = NO;
        sc.contentSize = CGSizeMake(pw * 3.0, areaH + 34.0);
        sc.delegate = gMgr;
        [panel.contentView addSubview:sc];
        for (NSInteger i = 0; i < 3; i++) {
            CGFloat w = (kMWSizeR[i] + 1) * cellW, h = (kMWSizeD[i] + 1) * cellH;
            UIView *page = [[UIView alloc] initWithFrame:CGRectMake(i * pw, 0, pw, areaH + 34.0)];
            [sc addSubview:page];
            MWWidgetView *pv = [[MWWidgetView alloc] initWithType:type col:0 row:0 up:0 down:0 left:0 right:0];
            pv.frame = CGRectMake((pw - w) / 2.0, (areaH - h) / 2.0, w, h);
            pv.userInteractionEnabled = NO;
            pv.alpha = gPickOK[i] ? 1.0 : 0.35;
            [page addSubview:pv];
            [pv layoutIfNeeded];
            @try {
                if (MWIsWeatherType(type)) {
                    NSDictionary *cch = [NSDictionary dictionaryWithContentsOfFile:kMWCache];
                    if ([cch isKindOfClass:[NSDictionary class]] && cch[@"temp"]) [pv applyInfo:cch stale:YES];
                } else if ([type isEqualToString:@"photo"]) {
                    [pv applyPhoto];
                } else {
                    [pv refresh];
                }
            } @catch (...) {}
            UILabel *nl = [[UILabel alloc] initWithFrame:CGRectMake(10, areaH + 6.0, pw - 20, 22)];
            nl.text = gPickOK[i] ? [NSString stringWithFormat:@"%@  %@", names[i], dims[i]] : [NSString stringWithFormat:@"%@ \u2014 %@", names[i], MWL(dup ? @"Déjà sur cette page" : @"Pas assez de place")];
            nl.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
            nl.font = [UIFont systemFontOfSize:15];
            nl.textAlignment = NSTextAlignmentCenter;
            nl.adjustsFontSizeToFitWidth = YES;
            nl.minimumScaleFactor = 0.7;
            [page addSubview:nl];
        }
        if (first > 0) sc.contentOffset = CGPointMake(first * pw, 0);
        UIPageControl *dots = [[UIPageControl alloc] initWithFrame:CGRectMake(0, 52 + areaH + 34.0, pw, 26)];
        dots.numberOfPages = 3;
        dots.userInteractionEnabled = NO;
        [panel.contentView addSubview:dots];
        UIButton *add = [UIButton buttonWithType:UIButtonTypeCustom];
        add.frame = CGRectMake(20, ph - 64, pw - 40, 48);
        add.backgroundColor = blue;
        add.layer.cornerRadius = 24.0;
        [add setTitle:MWL(@"Ajouter le widget") forState:UIControlStateNormal];
        [add setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        add.titleLabel.font = [UIFont boldSystemFontOfSize:17];
        [add addTarget:gMgr action:@selector(pickAddTapped:) forControlEvents:UIControlEventTouchUpInside];
        [panel.contentView addSubview:add];
        gPickScroll = sc;
        gPickDots = dots;
        gPickAdd = add;
        MWPickUpdate();
    } else {
        // ----- ecran 1 : liste des widgets -----
        UIScrollView *sc = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 52, pw, ph - 52)];
        sc.contentSize = CGSizeMake(pw, listH - 52.0);
        [panel.contentView addSubview:sc];
        CGFloat y = 2.0;
        if (gPushAPI) {
            UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(20, y, pw - 40, 28)];
            h.text = MWL(@"Général");
            h.textColor = blue;
            h.font = [UIFont boldSystemFontOfSize:17];
            [sc addSubview:h];
            y += 32.0;
            UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(20, y, pw - 100, 48)];
            sl.text = MWL(@"Personnaliser : libérer la place");
            sl.textColor = [UIColor whiteColor];
            sl.font = [UIFont systemFontOfSize:16];
            sl.numberOfLines = 2;
            [sc addSubview:sl];
            UISwitch *sw = [[UISwitch alloc] init];
            sw.center = CGPointMake(pw - 20 - sw.bounds.size.width / 2.0, y + 24);
            sw.on = gPush;
            [sw addTarget:gMgr action:@selector(pushSwitched:) forControlEvents:UIControlEventValueChanged];
            [sc addSubview:sw];
            y += 52.0;
        }
        UILabel *h2 = [[UILabel alloc] initWithFrame:CGRectMake(20, y, pw - 40, 28)];
        h2.text = MWL(@"Widgets");
        h2.textColor = blue;
        h2.font = [UIFont boldSystemFontOfSize:17];
        [sc addSubview:h2];
        y += 32.0;
        BOOL appsHdr = NO;
        for (NSString *t in types) {
            if (!appsHdr && [t hasPrefix:@"app:"]) {
                appsHdr = YES;
                UILabel *h3 = [[UILabel alloc] initWithFrame:CGRectMake(20, y, pw - 40, 28)];
                h3.text = MWL(@"Apps");
                h3.textColor = blue;
                h3.font = [UIFont boldSystemFontOfSize:17];
                [sc addSubview:h3];
                y += 32.0;
            }
            UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
            row.frame = CGRectMake(0, y, pw, 52);
            row.accessibilityIdentifier = t;
            row.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
            row.contentEdgeInsets = UIEdgeInsetsMake(0, 20, 0, 40);
            [row setTitle:MWTypeTitle(t) forState:UIControlStateNormal];
            [row setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            row.titleLabel.font = [UIFont systemFontOfSize:18];
            [row addTarget:gMgr action:@selector(galleryRowTapped:) forControlEvents:UIControlEventTouchUpInside];
            UILabel *chev = [[UILabel alloc] initWithFrame:CGRectMake(pw - 40, 0, 28, 52)];
            chev.text = @"\u203A";
            chev.textColor = [UIColor colorWithWhite:1.0 alpha:0.5];
            chev.font = [UIFont systemFontOfSize:28];
            chev.textAlignment = NSTextAlignmentRight;
            [row addSubview:chev];
            [sc addSubview:row];
            y += 52.0;
        }
    }
    [lv addSubview:dim];
    dim.layer.zPosition = 10000.0;   // toujours devant les widgets, quel que soit l'ordre des vues
    gPicker = dim;
}

static void MWShowPicker(MWPage *pg) { MWBuildPicker(pg, nil); }

// ---------- galerie : choisir la photo d'un widget Photo ----------
static void MWDismissGallery(void) {
    [gGallery removeFromSuperview];
    gGallery = nil;
    gGalPaths = nil;
    gGalShown = 0;
    gGalScroll = nil;
}

// photos les plus recentes de l'iPad (pellicule et captures d'ecran)
// toutes les photos de l'iPad (pellicule, photos synchronisees, flux de photos), de la plus recente a la plus ancienne
static NSArray *MWAllPhotos(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *roots = @[@"/var/mobile/Media/DCIM", @"/var/mobile/Media/PhotoData/Sync", @"/var/mobile/Media/PhotoStreamsData", @"/var/mobile/Media/PhotoData/PhotoCloudSharingData"];
    NSSet *exts = [NSSet setWithObjects:@"jpg", @"jpeg", @"png", @"tif", @"tiff", @"gif", nil];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *root in roots) {
        if (![fm fileExistsAtPath:root]) continue;
        NSDirectoryEnumerator *en = [fm enumeratorAtURL:[NSURL fileURLWithPath:root] includingPropertiesForKeys:@[NSURLContentModificationDateKey, NSURLIsDirectoryKey]
                                                options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:^BOOL(NSURL *u, NSError *e) { return YES; }];
        for (NSURL *u in en) {
            @autoreleasepool {
                NSString *ext = [[u pathExtension] lowercaseString];
                if (![exts containsObject:ext]) continue;
                NSString *low = [[u path] lowercaseString];
                if ([low rangeOfString:@"/thumbnails/"].location != NSNotFound || [low rangeOfString:@".thm"].location != NSNotFound) continue;
                NSDate *d = nil;
                [u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil];
                [items addObject:@{@"p": [u path], @"d": d ?: [NSDate distantPast]}];
            }
        }
    }
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [y[@"d"] compare:x[@"d"]]; }];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:items.count];
    for (NSDictionary *it in items) [out addObject:it[@"p"]];
    return out;
}

static const NSUInteger kMWGalBatch = 60;

static void MWGalleryAppend(void) {
    UIScrollView *sc = gGalScroll;
    if (!sc || !gGalPaths || gGalShown >= gGalPaths.count) return;
    NSUInteger from = gGalShown, to = MIN(gGalPaths.count, from + kMWGalBatch);
    NSMutableArray *btns = [NSMutableArray array];
    for (NSUInteger i = from; i < to; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(10 + (i % 3) * 108, (i / 3) * 108, 100, 100);
        b.backgroundColor = [UIColor colorWithWhite:0.36 alpha:1.0];
        b.layer.cornerRadius = 10.0;
        b.clipsToBounds = YES;
        b.imageView.contentMode = UIViewContentModeScaleAspectFill;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
        b.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
        b.accessibilityIdentifier = gGalPaths[i];
        [b addTarget:gMgr action:@selector(photoTapped:) forControlEvents:UIControlEventTouchUpInside];
        [sc addSubview:b];
        [btns addObject:b];
    }
    gGalShown = to;
    sc.contentSize = CGSizeMake(340, ((to + 2) / 3) * 108 + 8);
    NSArray *paths = gGalPaths;
    UIView *token = gGallery;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        for (NSUInteger k = 0; k < btns.count; k++) {
            @autoreleasepool {
                if (gGallery != token) return;   // galerie fermee
                UIImage *th = MWSquareThumb(MWLoadScaled(paths[from + k], 200), 100);
                UIButton *b = btns[k];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gGallery == token && th) [b setImage:th forState:UIControlStateNormal];
                });
            }
        }
    });
}

static void MWShowGallery(MWWidgetView *w) {
    UIView *lv = w.page.host;
    if (!lv) return;
    MWDismissGallery();
    MWDismissPicker();
    gGalleryTarget = w;
    gGalPaths = MWAllPhotos();
    gGalShown = 0;

    UIView *dim = [[UIView alloc] initWithFrame:lv.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:gMgr action:@selector(dismissGallery)]];

    CGFloat ph = MIN(MAX(300.0, lv.bounds.size.height - 160.0), 560.0);
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 340, ph)];
    panel.center = CGPointMake(CGRectGetMidX(lv.bounds), CGRectGetMidY(lv.bounds));
    panel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    panel.backgroundColor = [UIColor colorWithWhite:0.14 alpha:0.97];
    panel.layer.cornerRadius = 24.0;
    [dim addSubview:panel];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 14, 308, 30)];
    title.text = [NSString stringWithFormat:@"%@ (%lu)", MWL(@"Photos"), (unsigned long)gGalPaths.count];
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textAlignment = NSTextAlignmentCenter;
    [panel addSubview:title];

    UIScrollView *sc = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 54, 340, ph - 62)];
    sc.delegate = gMgr;
    [panel addSubview:sc];
    gGalScroll = sc;
    if (!gGalPaths.count) {
        UILabel *m = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, 308, 40)];
        m.text = MWL(@"Aucune photo trouvée");
        m.textColor = [UIColor colorWithWhite:1.0 alpha:0.8];
        m.font = [UIFont systemFontOfSize:15];
        m.textAlignment = NSTextAlignmentCenter;
        [sc addSubview:m];
    }
    [lv addSubview:dim];
    dim.layer.zPosition = 10000.0;   // toujours devant les widgets, quel que soit l'ordre des vues
    gGallery = dim;
    MWGalleryAppend();   // le reste arrive au fur et a mesure du defilement
    MWLog([NSString stringWithFormat:@"galerie: %lu photo(s)", (unsigned long)gGalPaths.count]);
}

static void MWDismissColors(void) {
    [gColorPanel removeFromSuperview];
    gColorPanel = nil;
}

// petite fenetre « Couleur » : pastilles rondes, la premiere rend la couleur d'origine
static void MWShowColors(MWWidgetView *w) {
    UIView *lv = w.page.host;
    if (!lv) return;
    MWDismissColors();
    MWDismissPicker();
    gColorTarget = w;
    UIViewAutoresizing flex = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIView *dim = [[UIView alloc] initWithFrame:lv.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    dim.autoresizingMask = flex;
    [dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:gMgr action:@selector(dismissColors)]];

    CGFloat pw = MIN(320.0, lv.bounds.size.width - 40.0);
    NSInteger perRow = 4, n = kMWTintCount + 1;
    NSInteger rows = (n + perRow - 1) / perRow;
    CGFloat d = 52.0, gap = (pw - perRow * d) / (perRow + 1);
    CGFloat ph = 62.0 + rows * (d + 14.0) + 10.0;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, pw, ph)];
    panel.center = CGPointMake(CGRectGetMidX(lv.bounds), CGRectGetMidY(lv.bounds));
    panel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    panel.backgroundColor = [UIColor colorWithWhite:0.14 alpha:0.97];
    panel.layer.cornerRadius = 24.0;
    [dim addSubview:panel];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 14, pw - 32, 30)];
    title.text = MWL(@"Couleur");
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:20];
    title.textAlignment = NSTextAlignmentCenter;
    [panel addSubview:title];

    for (NSInteger i = 0; i < n; i++) {
        NSInteger r = i / perRow, c = i % perRow;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(gap + c * (d + gap), 56.0 + r * (d + 14.0), d, d);
        b.layer.cornerRadius = d / 2.0;
        b.tag = i;
        UIColor *col = nil;
        if (i == 0) {
            b.backgroundColor = [UIColor colorWithWhite:0.32 alpha:1.0];
            [b setTitle:MWL(@"Original") forState:UIControlStateNormal];
            b.titleLabel.font = [UIFont boldSystemFontOfSize:10];
            b.titleLabel.adjustsFontSizeToFitWidth = YES;
            b.titleLabel.minimumScaleFactor = 0.6;
        } else if (MWTintColors(i, &col, NULL, NULL)) {
            b.backgroundColor = col;
        }
        if (i == w.tintIndex) {
            b.layer.borderWidth = 3.0;
            b.layer.borderColor = [UIColor whiteColor].CGColor;
        }
        [b addTarget:gMgr action:@selector(swatchTapped:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];
    }
    [lv addSubview:dim];
    dim.layer.zPosition = 10000.0;   // toujours devant les widgets, quel que soit l'ordre des vues
    gColorPanel = dim;
}

@implementation MWManager

- (void)colorTapped:(UIButton *)b {
    UIView *v = b.superview;
    if ([v isKindOfClass:[MWWidgetView class]]) MWShowColors((MWWidgetView *)v);
}

- (void)swatchTapped:(UIButton *)b {
    MWWidgetView *w = gColorTarget;
    if (w) {
        [w applyTint:b.tag];
        MWSaveAll();
        MWLog([NSString stringWithFormat:@"couleur du widget %@ : %ld", w.type, (long)b.tag]);
    }
    MWDismissColors();
}

- (void)dismissColors { MWDismissColors(); }

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }

// on ne deplace un widget qu'en mode edition, et pas quand on touche une poignee
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if ([g isKindOfClass:[UIPanGestureRecognizer class]]) return gEditing;
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    if ([g.view isKindOfClass:[MWWidgetView class]] && t.view && t.view.tag >= 901) return NO;
    return YES;
}

- (void)clickTapped:(UIButton *)b {
    if (gEditing) return;
    NSString *key = b.accessibilityIdentifier;
    if (!key.length) return;
    MWToggleSet(key, !MWToggleGet(key));
    MWEachWidget(^(MWWidgetView *w) { if (MWIsClickType(w.type)) [w refreshClick]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MWEachWidget(^(MWWidgetView *w) { if (MWIsClickType(w.type)) [w refreshClick]; });
    });
}

- (void)clickSlider:(UISlider *)sl {
    if (gEditing) return;
    @try { [UIScreen mainScreen].brightness = sl.value; } @catch (...) {}
    UIView *p = sl.superview;
    if ([p isKindOfClass:[MWWidgetView class]]) [(MWWidgetView *)p refreshClick];
}

- (void)widgetLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan && !gEditing) MWEnterEditing();
}

- (void)widgetTap:(UITapGestureRecognizer *)g {
    if (gEditing) { MWExitEditing(); return; }
    MWWidgetView *w = (MWWidgetView *)g.view;
    if ([w isKindOfClass:[MWWidgetView class]] && [w.type isEqualToString:@"photo"]) MWShowGallery(w);
    else if ([w isKindOfClass:[MWWidgetView class]] && [w.type hasPrefix:@"app:"]) MWLaunchApp([w.type substringFromIndex:4]);
}

- (void)widgetPan:(UIPanGestureRecognizer *)g {
    MWWidgetView *w = (MWWidgetView *)g.view;
    if (![w isKindOfClass:[MWWidgetView class]]) return;
    MWPage *pg = w.page;
    UIView *lv = pg.host;
    if (!lv) return;
    if (g.state == UIGestureRecognizerStateBegan) {
        w.dragStart = w.center;
        gDragging = YES;
        MWScrollLock(YES, lv);
        [lv bringSubviewToFront:w];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:lv];
        w.center = CGPointMake(w.dragStart.x + t.x, w.dragStart.y + t.y);
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) {
        MWScrollLock(NO, lv);
        gDragging = NO;
        CGFloat cw = MWCellW(lv), ch = 0, top0 = 0;
        MWRowGeometry(lv, &top0, &ch);
        CGFloat leftX = w.center.x - w.bounds.size.width / 2.0 - kMWInsetX;
        CGFloat topY = w.center.y - w.bounds.size.height / 2.0 - (top0 - kMWUpOff);
        NSInteger nc = w.left + w.right, nr = w.up + w.down;
        NSInteger c0 = MWCLAMP((NSInteger)lround(leftX / cw), 0, MWCols(lv) - 1 - nc);
        NSInteger r0 = MWCLAMP((NSInteger)lround(topY / ch), 0, MWMaxRows(lv) - 1 - nr);
        if (g.state == UIGestureRecognizerStateEnded && MWRectFree(pg, w, c0, r0, c0 + nc, r0 + nr)) {
            w.col = c0 + w.left;
            w.row = r0 + w.up;
            MWSaveAll();
        }
        [lv bringSubviewToFront:w];
        [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ MWLayout(pg); } completion:nil];
        MWRelayoutIcons(pg);
    }
}

// poignees d'angle : agrandir par cran (+1 place d'app, 2 max de chaque cote), avec ressort
- (void)handlePan:(UIPanGestureRecognizer *)g {
    UIView *h = g.view;
    MWWidgetView *w = (MWWidgetView *)h.superview;
    if (![w isKindOfClass:[MWWidgetView class]]) return;
    MWPage *pg = w.page;
    UIView *lv = pg.host;
    if (!lv) return;
    if (g.state == UIGestureRecognizerStateBegan) {
        w.i0up = w.up; w.i0down = w.down; w.i0left = w.left; w.i0right = w.right;
        gDragging = YES;
        MWScrollLock(YES, lv);
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:lv];
        CGFloat cw = MWCellW(lv), ch = 0, top0 = 0;
        MWRowGeometry(lv, &top0, &ch);
        NSInteger dc = (NSInteger)lround(t.x / cw), dr = (NSInteger)lround(t.y / ch);
        NSInteger nu = w.up, nd = w.down, nl = w.left, nr = w.right;
        if (h.tag == 901) { nr = MWCLAMP(w.i0right + dc, 0, 2); nd = MWCLAMP(w.i0down + dr, 0, 2); }
        else { nl = MWCLAMP(w.i0left - dc, 0, 2); nu = MWCLAMP(w.i0up - dr, 0, 2); }
        if (nu != w.up || nd != w.down || nl != w.left || nr != w.right) {
            if (MWRectFree(pg, w, w.col - nl, w.row - nu, w.col + nr, w.row + nd)) {
                w.up = nu; w.down = nd; w.left = nl; w.right = nr;
                [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0.5 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ MWLayout(pg); } completion:nil];
                MWRelayoutIcons(pg);
            }
        }
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) {
        gDragging = NO;
        MWScrollLock(NO, lv);
        MWSaveAll();
    }
}

- (void)deleteTapped:(UIButton *)b {
    UIView *v = b.superview;
    if ([v isKindOfClass:[MWWidgetView class]]) MWRemove((MWWidgetView *)v);
}

- (void)plusTapped:(UIButton *)b {
    for (MWPage *pg in [gPages allValues]) {
        if (pg.plusButton == b) { MWShowPicker(pg); return; }
    }
}

- (void)musicTapped:(UIButton *)b {
    if (!gMRSend) return;
    int cmd = b.tag == 1 ? 5 : (b.tag == 3 ? 4 : 2);   // precedent, suivant, lecture/pause
    gMRSend(cmd, nil);
    UIView *v = b.superview;
    if ([v isKindOfClass:[MWWidgetView class]]) {
        MWWidgetView *w = (MWWidgetView *)v;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [w refresh]; });
    }
}

- (void)pickTapped:(UIButton *)b {
    NSString *t = b.accessibilityIdentifier;
    MWPage *pg = gPickerPage;
    MWDismissPicker();
    if (t && pg) MWAddType(pg, t);
}

- (void)typeSwitched:(UISwitch *)sw {
    NSString *t = sw.accessibilityIdentifier;
    MWPage *pg = gPickerPage;
    if (!t || !pg) return;
    if (sw.on) {
        NSUInteger before = pg.widgets.count;
        MWAddType(pg, t);
        if (pg.widgets.count == before) [sw setOn:NO animated:YES];   // page pleine (5 max) ou plus de place
    } else {
        MWWidgetView *victim = nil;
        for (MWWidgetView *w in pg.widgets) { if ([w.type isEqualToString:t]) victim = w; }
        if (victim) MWRemove(victim);
    }
}

- (void)pushSwitched:(UISwitch *)sw {
    gPush = sw.on;
    @try { [@{@"push": @(gPush)} writeToFile:kMWOptions atomically:YES]; } @catch (...) {}
    for (MWPage *pg in [gPages allValues]) MWRelayoutIcons(pg);
}

- (void)photoTapped:(UIButton *)b {
    MWWidgetView *w = gGalleryTarget;
    NSString *p = b.accessibilityIdentifier;
    MWDismissGallery();
    if (w && p.length) {
        w.photoPath = p;
        [w applyPhoto];
        MWSaveAll();
    }
}

- (void)dismissGallery { MWDismissGallery(); }

- (void)dismissPicker { MWDismissPicker(); }

- (void)galleryRowTapped:(UIButton *)b {
    MWPage *pg = gPickerPage;
    NSString *t = b.accessibilityIdentifier;
    if (pg && t.length) MWBuildPicker(pg, t);
}

- (void)pickBack {
    MWPage *pg = gPickerPage;
    if (pg) MWBuildPicker(pg, nil);
}

- (void)pickAddTapped:(UIButton *)b {
    MWPage *pg = gPickerPage;
    NSString *t = gPickType;
    NSInteger i = MWPickPageNow();
    BOOL ok = gPickOK[i];
    MWDismissPicker();
    if (pg && t && ok) MWAddTypeSized(pg, t, kMWSizeR[i], kMWSizeD[i]);
}

- (void)scrollViewDidScroll:(UIScrollView *)sv {
    if (sv == gPickScroll) MWPickUpdate();
    else if (sv == gGalScroll && sv.contentOffset.y + sv.bounds.size.height > sv.contentSize.height - 400.0) MWGalleryAppend();
}

- (void)tick:(NSTimer *)t {
    gTicks++;
    __block BOOL hasWeather = NO;
    MWEachWidget(^(MWWidgetView *w) {
        if (MWIsWeatherType(w.type)) hasWeather = YES;
        else if (![w.type isEqualToString:@"musique"]) [w refresh];
    });
    if (hasWeather && gTicks % 60 == 0) MWFetch(0, nil);   // toutes les 30 minutes
}

- (void)fastTick:(NSTimer *)t {
    static int n = 0;
    n++;
    MWEachWidget(^(MWWidgetView *w) {
        if ([w.type isEqualToString:@"horlogeana"] || (n % 2 == 0 && [w.type isEqualToString:@"horloge"]) || (n % 4 == 0 && [w.type hasPrefix:@"app:"]) || (n % 4 == 0 && MWIsClickType(w.type))) [w refresh];
    });
    if (gBurst > 0) { gBurst--; MWHeal(); } else if (n % 4 == 0) MWHeal();
}

- (void)musicTick:(NSTimer *)t {
    MWEachWidget(^(MWWidgetView *w) { if ([w.type isEqualToString:@"musique"] && w.window) [w refresh]; });
}

- (void)battChanged {
    MWEachWidget(^(MWWidgetView *w) { if ([w.type isEqualToString:@"batterie"]) [w refresh]; });
}

@end

// ---------- accrochage aux pages de l'ecran d'accueil ----------
static BOOL MWIsPageList(UIView *lv) {
    NSString *cn = NSStringFromClass([lv class]);
    return [cn isEqualToString:@"SBIconListView"] || [cn isEqualToString:@"SBRootIconListView"];
}

// numero de la page (0 = 1re page) ; si on ne sait pas, on le deduit de la position
static NSInteger MWPageIndex(UIView *lv) {
    @try {
        id model = [lv valueForKey:@"model"];
        id folder = [model valueForKey:@"folder"];
        NSArray *lists = [folder valueForKey:@"lists"];
        if ([lists isKindOfClass:[NSArray class]]) {
            NSUInteger i = [lists indexOfObjectIdenticalTo:model];
            if (i != NSNotFound) return (NSInteger)i;
        }
    } @catch (...) {}
    return MAX(0, (NSInteger)lround(lv.frame.origin.x / MAX(1.0, lv.bounds.size.width)));
}

// ---------- ville selon la region de l'iPad (fuseau horaire) ----------
static void MWApplyCityLabels(void) {
    MWEachWidget(^(MWWidgetView *w) {
        if ([w.type isEqualToString:@"meteo"]) w.cityLabel.text = gCity ?: kMWCity;
        else if ([w.type isEqualToString:@"previsions"]) w.cityLabel.text = [NSString stringWithFormat:@"%@ · %@", MWL(@"Prévisions"), gCity ?: kMWCity];
    });
}

static void MWPlaceDone(void) {
    gPlaceReady = YES;
    MWApplyCityLabels();
    MWFetch(0, nil);
}

static void MWGeocode(NSString *city, NSString *tz, NSUInteger attempt) {
    NSString *enc = [city stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *proto = attempt == 0 ? @"https" : @"http";
    NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@://geocoding-api.open-meteo.com/v1/search?name=%@&count=1", proto, enc]];
    if (!u) { MWPlaceDone(); return; }
    [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *res = nil;
        @try {
            id j = (d && !e) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if ([j isKindOfClass:[NSDictionary class]]) {
                id r0 = MWAt(j[@"results"], 0);
                if ([r0 isKindOfClass:[NSDictionary class]] && MWNum(r0[@"latitude"]) && MWNum(r0[@"longitude"])) res = r0;
            }
        } @catch (...) {}
        dispatch_async(dispatch_get_main_queue(), ^{
            if (res) {
                gLat = [MWNum(res[@"latitude"]) doubleValue];
                gLon = [MWNum(res[@"longitude"]) doubleValue];
                gCity = ([res[@"name"] isKindOfClass:[NSString class]] && [res[@"name"] length]) ? res[@"name"] : city;
                @try { [@{@"lat": @(gLat), @"lon": @(gLon), @"city": gCity, @"tz": tz} writeToFile:kMWPlace atomically:YES]; } @catch (...) {}
                MWLog([NSString stringWithFormat:@"ville de la region (%@): %@ (%.3f, %.3f)", tz, gCity, gLat, gLon]);
                MWPlaceDone();
            } else if (attempt == 0) {
                MWGeocode(city, tz, 1);
            } else {
                MWLog(@"ville introuvable : ville par defaut");
                MWPlaceDone();
            }
        });
    }] resume];
}

static void MWRegionPlace(void) {
    NSString *tz = [NSTimeZone localTimeZone].name ?: @"";
    NSDictionary *pl = [NSDictionary dictionaryWithContentsOfFile:kMWPlace];
    if ([pl isKindOfClass:[NSDictionary class]] && [pl[@"tz"] isEqualToString:tz] && pl[@"lat"] && pl[@"lon"]) {   // deja trouvee pour ce fuseau
        gLat = [pl[@"lat"] doubleValue];
        gLon = [pl[@"lon"] doubleValue];
        if ([pl[@"city"] isKindOfClass:[NSString class]]) gCity = pl[@"city"];
        return;
    }
    NSString *city = [[[tz componentsSeparatedByString:@"/"] lastObject] stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    if (!city.length || [tz hasPrefix:@"GMT"] || [tz hasPrefix:@"Etc"] || [tz hasPrefix:@"UTC"]) return;   // pas de ville : valeurs par defaut
    gPlaceReady = NO;
    MWGeocode(city, tz, 0);
}

// remet tout en place : grille relue, widgets replaces, icones repoussees
static void MWResync(void) {
    for (NSNumber *k in [gPages allKeys]) { MWPage *pg = gPages[k]; pg.sig = 0; pg.fit = nil; }
    MWHeal();
}

static void MWBoot(void) {
    gMgr = [[MWManager alloc] init];
    gPages = [NSMutableDictionary dictionary];
    gSaved = MWLoadSaved();
    MWRegionPlace();
    @try {
        id ic = [%c(SBIconController) sharedInstance];
        gSBEditAPI = (ic && [ic respondsToSelector:@selector(isEditing)] && [ic respondsToSelector:@selector(setIsEditing:)]);
    } @catch (...) {}
    @try {
        NSDictionary *o = [NSDictionary dictionaryWithContentsOfFile:kMWOptions];
        if ([o isKindOfClass:[NSDictionary class]] && o[@"push"]) gPush = [o[@"push"] boolValue];
    } @catch (...) {}
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;
    [[NSNotificationCenter defaultCenter] addObserver:gMgr selector:@selector(battChanged) name:UIDeviceBatteryLevelDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:gMgr selector:@selector(battChanged) name:UIDeviceBatteryStateDidChangeNotification object:nil];
    MWLoadMR();
    [NSTimer scheduledTimerWithTimeInterval:30.0 target:gMgr selector:@selector(tick:) userInfo:nil repeats:YES];
    [NSTimer scheduledTimerWithTimeInterval:3.0 target:gMgr selector:@selector(musicTick:) userInfo:nil repeats:YES];
    [NSTimer scheduledTimerWithTimeInterval:0.5 target:gMgr selector:@selector(fastTick:) userInfo:nil repeats:YES];
    MWLog([NSString stringWithFormat:@"demarrage: %lu widget(s) sauvegardes, API edition SpringBoard: %d", (unsigned long)gSaved.count, (int)gSBEditAPI]);
    CFNotificationCenterRef dc = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(dc, NULL, MWWakeCB, CFSTR("com.apple.springboard.lockstate"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, NULL, MWWakeCB, CFSTR("com.apple.springboard.hasBlankedScreen"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *nt) { gBurst = 10; }];
    // rotation de l'iPad : on remet widgets et icones dans la nouvelle grille, pendant puis juste apres l'animation
    void (^rot)(NSNotification *) = ^(NSNotification *nt) {
        gBurst = MAX(gBurst, 8);
        MWResync();
        for (NSNumber *dl in @[@0.25, @0.6, @1.2]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([dl doubleValue] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MWResync(); });
        }
    };
    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:rot];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidChangeStatusBarOrientationNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:rot];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillChangeStatusBarOrientationNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *nt) {
        for (NSNumber *k in [gPages allKeys]) { MWPage *pg = gPages[k]; pg.sig = 0; pg.fit = nil; }
    }];
    // apres un respring : SpringBoard demarre en portrait puis se met dans l'orientation reelle, les icones arrivent par morceaux.
    // on verifie souvent pendant les premieres secondes, puis a intervalles espaces
    gBurst = 14;
    for (NSNumber *dl in @[@1.0, @2.5, @5.0, @9.0, @15.0, @25.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([dl doubleValue] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MWResync(); });
    }
}

// Fenetres flottantes (menu des widgets, galerie de photos, couleurs) : elles doivent rester AU-DESSUS des widgets.
static BOOL MWIsOverlay(UIView *o) {
    return o && (o == gPicker || o == gGallery || o == gColorPanel);
}

// Les widgets restent toujours au-dessus des icones (jamais derriere une app), mais en dessous des fenetres flottantes.
static void MWRaiseWidgets(MWPage *pg, UIView *lv) {
    if (gDragging || !lv) return;
    NSArray *sv = lv.subviews;
    for (MWWidgetView *w in pg.widgets) {
        if (w.superview != lv) { [lv addSubview:w]; continue; }
        NSUInteger i = [sv indexOfObject:w];
        BOOL needs = NO;
        for (NSUInteger j = i + 1; j < sv.count; j++) {
            UIView *o = sv[j];
            if (![o isKindOfClass:[MWWidgetView class]] && o != pg.plusButton && !MWIsOverlay(o)) { needs = YES; break; }
        }
        if (needs) [lv bringSubviewToFront:w];
    }
    // les fenetres flottantes de cette page repassent devant tout (widgets compris)
    UIView *ovs[3] = { gPicker, gColorPanel, gGallery };
    for (int k = 0; k < 3; k++) {
        UIView *o = ovs[k];
        if (o && o.superview == lv && lv.subviews.lastObject != o) [lv bringSubviewToFront:o];
    }
}

static void MWBind(MWPage *pg, UIView *lv) {
    pg.host = lv;
    for (MWWidgetView *w in pg.widgets) [lv addSubview:w];
    if (!pg.plusButton) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(16, 28, 74, 34);
        b.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.75];
        b.layer.cornerRadius = 17.0;
        [b setTitle:MWL(@"Modifier") forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont boldSystemFontOfSize:16];
        b.adjustsImageWhenHighlighted = NO;
        [b addTarget:gMgr action:@selector(plusTapped:) forControlEvents:UIControlEventTouchUpInside];
        pg.plusButton = b;
    }
    pg.plusButton.hidden = !gEditing;
    [lv addSubview:pg.plusButton];
    MWLayout(pg);
}

static void MWSyncEditing(void) {
    if (!gSBEditAPI) return;
    @try {
        BOOL ed = [[%c(SBIconController) sharedInstance] isEditing];
        if (ed != gEditing) MWSetEditing(ed);
    } @catch (...) {}
}

static void MWAttach(UIView *lv) {
    @try {
        if (!MWIsPageList(lv)) return;
        if (lv.bounds.size.width < 50.0 || lv.bounds.size.height < 50.0) return;   // liste pas encore dimensionnee : on attend
        if (!gPages) MWBoot();
        MWPage *pg = MWPageOf(lv);
        if (!pg) {
            NSInteger idx = MWPageIndex(lv);
            MWPage *ex = gPages[@(idx)];
            if (ex) {
                UIView *old = ex.host;
                if (old && old.superview && old.window && old.bounds.size.width >= 50.0) return;   // une autre liste vivante porte deja cette page
                pg = ex;
            } else {
                pg = [[MWPage alloc] init];
                pg.index = idx;
                pg.widgets = [NSMutableArray array];
                gPages[@(idx)] = pg;
                for (NSDictionary *d in gSaved) {
                    if ([d[@"page"] integerValue] != idx) continue;
                    MWWidgetView *w = [[MWWidgetView alloc] initWithType:d[@"type"] col:[d[@"col"] integerValue] row:[d[@"row"] integerValue]
                                                                      up:[d[@"up"] integerValue] down:[d[@"down"] integerValue]
                                                                    left:[d[@"left"] integerValue] right:[d[@"right"] integerValue]];
                    w.page = pg;
                    w.photoPath = d[@"photo"];
                    if ([d[@"land"] isKindOfClass:[NSDictionary class]]) w.layL = d[@"land"];
                    if ([d[@"tint"] integerValue] > 0) [w applyTint:[d[@"tint"] integerValue]];
                    [w setEditing:gEditing];
                    [pg.widgets addObject:w];
                }
            }
            BOOL fresh = (pg.host == nil);
            MWBind(pg, lv);
            if (fresh) { for (MWWidgetView *w in pg.widgets) [w prime]; }
            MWLog([NSString stringWithFormat:@"page %ld accrochee (%@, x=%.0f, largeur=%.0f, hauteur=%.0f, %lu widget(s))", (long)idx, NSStringFromClass([lv class]), lv.frame.origin.x, lv.bounds.size.width, lv.bounds.size.height, (unsigned long)pg.widgets.count]);
            pg.sig = 0;
            dispatch_async(dispatch_get_main_queue(), ^{ MWHeal(); });
            return;
        }
        if (!gDragging) {
            MWLayout(pg);
            NSUInteger sg = MWPageSig(pg, lv);
            if (sg != pg.sig) { pg.sig = sg; MWRelayoutIcons(pg); }   // rotation ou widget deplace : les icones suivent
        }
        MWRaiseWidgets(pg, lv);
        MWSyncEditing();
        if (gEditing && pg.plusButton && lv.subviews.lastObject != pg.plusButton) { [lv bringSubviewToFront:pg.plusButton]; MWRaiseWidgets(pg, lv); }
    } @catch (NSException *e) {
        MWLog([NSString stringWithFormat:@"exception accroche: %@", e]);
    }
}

// Reparation : apres un changement de fond d'ecran ou un reveil, SpringBoard refait ses listes d'icones.
// On retrouve la liste visible, on y raccroche les widgets et on remet les icones a leur place.
static void MWHealWalk(UIView *v) {
    if (MWIsPageList(v)) { MWAttach(v); return; }
    for (UIView *sv in [v.subviews copy]) MWHealWalk(sv);
}

static void MWHeal(void) {
    @try {
        if (!gPages || gDragging) return;
        for (UIWindow *win in [[UIApplication sharedApplication] windows]) {
            if (!win.hidden) MWHealWalk(win);
        }
        for (NSNumber *k in [gPages allKeys]) {
            MWPage *pg = gPages[k];
            UIView *lv = pg.host;
            if (!lv || !lv.window || lv.bounds.size.width < 50.0) continue;
            BOOL moved = NO;
            for (MWWidgetView *w in pg.widgets) {
                if (w.superview != lv) { [lv addSubview:w]; moved = YES; }
            }
            NSUInteger sg = MWPageSig(pg, lv);
            // icones : seulement si la grille a change (rotation...) ou une fois apres le reveil, jamais en boucle (ca les faisait bouger)
            BOOL changed = (sg != pg.sig);
            if (moved || changed || gBurst == 9 || gBurst == 4) { pg.sig = sg; MWRelayoutIcons(pg); }
            if (moved || changed || gBurst > 0) MWLayout(pg);
            MWRaiseWidgets(pg, lv);
        }
    } @catch (...) {}
}

// Mode edition : le « – » rond des iOS recents a la place de la croix sur les icones d'apps.
static UIImage *MWMinusImage(void) {
    static UIImage *img = nil;
    if (img) return img;
    CGFloat d = 26.0;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(d, d), NO, 0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(c, [UIColor colorWithWhite:0.92 alpha:0.96].CGColor);
    CGContextFillEllipseInRect(c, CGRectMake(0, 0, d, d));
    CGContextSetStrokeColorWithColor(c, [UIColor colorWithWhite:0.18 alpha:1.0].CGColor);
    CGContextSetLineWidth(c, 2.6);
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextMoveToPoint(c, 7.5, d / 2.0);
    CGContextAddLineToPoint(c, d - 7.5, d / 2.0);
    CGContextStrokePath(c);
    img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static void MWApplyMinus(UIView *v, int depth) {
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        [b setImage:MWMinusImage() forState:UIControlStateNormal];
        [b setImage:MWMinusImage() forState:UIControlStateHighlighted];
        [b setBackgroundImage:nil forState:UIControlStateNormal];
        [b setBackgroundImage:nil forState:UIControlStateHighlighted];
        return;
    }
    if ([v isKindOfClass:[UIImageView class]]) {
        UIImageView *iv = (UIImageView *)v;
        if (iv.image != MWMinusImage()) iv.image = MWMinusImage();
        iv.contentMode = UIViewContentModeCenter;
        return;
    }
    if (depth < 3) { for (UIView *sv in v.subviews) MWApplyMinus(sv, depth + 1); }
}

static void MWFixCloseBox(UIView *iconView) {
    @try {
        for (UIView *sv in iconView.subviews) {
            NSString *cn = [NSStringFromClass([sv class]) lowercaseString];
            if ([cn rangeOfString:@"closebox"].location != NSNotFound || [cn rangeOfString:@"deletebadge"].location != NSNotFound) {
                MWApplyMinus(sv, 0);
            }
        }
    } @catch (...) {}
}

@interface SBIconView : UIView
@end

%hook SBIconView
- (void)layoutSubviews {
    %orig;
    MWFixCloseBox((UIView *)self);
}
%end

%hook SBIconListView
- (void)layoutSubviews {
    %orig;
    MWAttach(self);
}
- (void)didMoveToWindow {
    %orig;
    if (((UIView *)self).window) MWAttach(self);
}
- (void)didMoveToSuperview {
    %orig;
    if (((UIView *)self).superview) MWAttach(self);
}
- (void)setFrame:(CGRect)f {
    %orig;
    MWAttach(self);   // des que la liste a sa taille, les widgets sont poses (plus d'attente du tick de 0,5 s)
}
%end

%group MWPushHook
%hook SBIconListView
- (CGPoint)originForIconAtIndex:(NSUInteger)index {
    if (gBypass) return %orig;
    if (!gPages || !MWPageOf((UIView *)self)) MWAttach((UIView *)self);   // les widgets existent avant que les icones soient posees
    if (!gPush || !gPages) return %orig;
    MWPage *pg = MWPageOf((UIView *)self);
    if (!pg || !pg.widgets.count) return %orig;
    return %orig(MWMappedIndex(pg, index));
}
%end
%end

%group MWEditHook
%hook SBIconController
- (void)setIsEditing:(BOOL)editing {
    %orig;
    if (gPages) MWSetEditing(editing);
}
%end
%end

%ctor {
    %init;
    Class c = objc_getClass("SBIconController");
    if (c && class_getInstanceMethod(c, @selector(setIsEditing:))) {
        %init(MWEditHook);
    }
    Class lc = objc_getClass("SBIconListView");
    if (lc && class_getInstanceMethod(lc, @selector(originForIconAtIndex:))) {
        gPushAPI = YES;
        %init(MWPushHook);
    }
    MWLog([NSString stringWithFormat:@"MeteoWidget 6.5.0 charge (placement des icones: %d)", (int)gPushAPI]);
}
