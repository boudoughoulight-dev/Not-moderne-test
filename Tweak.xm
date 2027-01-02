// MeteoWidget 5.2.0 - widgets style iOS 18 pour iOS 9 (SpringBoard, armv7)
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
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *const kMWCity = @"Libreville";
static const double kMWLat = 0.4162;
static const double kMWLon = 9.4673;
static const CGFloat kMWBaseW = 170.0;       // taille de reference du contenu
static const CGFloat kMWBaseH = 148.0;
static const CGFloat kMWTop = 62.0;
static const CGFloat kMWInsetX = 10.0;       // marge a gauche/droite : un widget ne touche jamais une icone
static const CGFloat kMWUpOff = 6.0;         // le widget commence un peu au-dessus de la ligne d'icones
static const CGFloat kMWDownOff = 18.0;      // et s'arrete avant la ligne suivante
static const NSInteger kSW[5] = {1, 2, 2, 4, 4}, kSH[5] = {1, 1, 2, 2, 3};   // tailles
static const NSUInteger kMWMax = 5;          // widgets max par page
static const NSUInteger kMWLockMax = 5;      // ecran verrouille (comme l'esquisse)
static BOOL gLockDrag = NO;
static BOOL gPageDrag = NO;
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
@end

@interface SBIconController : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isEditing;
- (void)setIsEditing:(BOOL)editing;
@end

@class MWLockCtl;
static MWLockCtl *gLock = nil;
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
               @"Personnaliser : libérer la place": @"Customize: make room for widgets"};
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
               @"Personnaliser : libérer la place": @"Personalizar: hacer espacio"};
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
static NSArray *MWAppIDs(void) {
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

static NSArray *gNews = nil;   // articles : titre + image

// traduit les codes du flux (&#8217; &#x27; &eacute; ...) qui s'affichaient en series de chiffres
static NSString *MWDecode(NSString *in) {
    NSMutableString *m = [NSMutableString stringWithString:in ?: @""];
    for (NSString *k in @[@"<![CDATA[", @"]]>"]) [m replaceOccurrencesOfString:k withString:@"" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"&amp;" withString:@"&" options:0 range:NSMakeRange(0, m.length)];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"&#(x?)([0-9a-fA-F]+);" options:0 error:nil];
    for (NSTextCheckingResult *r in [[re matchesInString:m options:0 range:NSMakeRange(0, m.length)] reverseObjectEnumerator]) {
        NSString *num = [m substringWithRange:[r rangeAtIndex:2]];
        unsigned v = 0;
        if ([r rangeAtIndex:1].length) [[NSScanner scannerWithString:num] scanHexInt:&v];
        else v = (unsigned)[num intValue];
        if (!v || v > 0xFFFF) v = ' ';
        unichar c = (unichar)v;
        [m replaceCharactersInRange:r.range withString:[NSString stringWithCharacters:&c length:1]];
    }
    NSDictionary *named = @{@"&quot;": @"\"", @"&apos;": @"'", @"&rsquo;": @"’", @"&lsquo;": @"‘", @"&laquo;": @"«", @"&raquo;": @"»", @"&nbsp;": @" ",
                            @"&eacute;": @"é", @"&egrave;": @"è", @"&ecirc;": @"ê", @"&agrave;": @"à", @"&acirc;": @"â", @"&ccedil;": @"ç", @"&ocirc;": @"ô",
                            @"&ucirc;": @"û", @"&ugrave;": @"ù", @"&icirc;": @"î", @"&iuml;": @"ï", @"&hellip;": @"…", @"&lt;": @"<", @"&gt;": @">"};
    for (NSString *k in named) [m replaceOccurrencesOfString:k withString:named[k] options:0 range:NSMakeRange(0, m.length)];
    return [m stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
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
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<item>(.*?)</item>" options:NSRegularExpressionDotMatchesLineSeparators error:nil];
        NSRegularExpression *rt = [NSRegularExpression regularExpressionWithPattern:@"<title>(.*?)</title>" options:NSRegularExpressionDotMatchesLineSeparators error:nil];
        NSRegularExpression *ri = [NSRegularExpression regularExpressionWithPattern:@"<(?:enclosure|media:content|media:thumbnail)[^>]*url=\"([^\"]+)\"" options:0 error:nil];
        NSMutableArray *news = [NSMutableArray array];
        for (NSTextCheckingResult *r in [re matchesInString:xml options:0 range:NSMakeRange(0, xml.length)]) {
            if (news.count >= 5) break;
            NSString *item = [xml substringWithRange:[r rangeAtIndex:1]];
            NSTextCheckingResult *tm = [rt firstMatchInString:item options:0 range:NSMakeRange(0, item.length)];
            if (!tm) continue;
            NSString *ti = MWDecode([item substringWithRange:[tm rangeAtIndex:1]]);
            NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObject:ti forKey:@"t"];
            NSTextCheckingResult *im = [ri firstMatchInString:item options:0 range:NSMakeRange(0, item.length)];
            if (im) {
                NSData *data = [NSData dataWithContentsOfURL:[NSURL URLWithString:MWDecode([item substringWithRange:[im rangeAtIndex:1]])]];
                UIImage *pic = data ? [UIImage imageWithData:data] : nil;
                if (pic) d[@"i"] = pic;
            }
            [news addObject:d];
            [out appendFormat:@"%@\n", ti];
        }
        if (news.count) dispatch_async(dispatch_get_main_queue(), ^{ gNews = news; });
        return out.length ? out : nil;
    }
    return nil;
}

static NSArray *MWAllTypes(void) {
    NSMutableArray *a = [NSMutableArray arrayWithArray:@[@"meteo", @"previsions", @"musique", @"horloge", @"horlogeana", @"date", @"mois", @"photo", @"batterie", @"stockage", @"memoire", @"lune", @"decompte", @"calendrier", @"rappels", @"notes", @"actus"]];
    for (NSString *b in MWAppIDs()) { if (MWSBApp(b)) [a addObject:[@"app:" stringByAppendingString:b]]; }
    return a;
}

static NSString *MWTypeTitle(NSString *t) {
    if ([t hasPrefix:@"app:"]) return MWAppName([t substringFromIndex:4]);
    NSDictionary *emo = @{@"meteo": @"☁️", @"previsions": @"📆", @"musique": @"🎵", @"horloge": @"🕐", @"horlogeana": @"🕰", @"date": @"📅", @"mois": @"🗓",
                          @"photo": @"🖼", @"batterie": @"🔋", @"stockage": @"💾", @"memoire": @"🧠", @"lune": @"🌙", @"decompte": @"🎆", @"calendrier": @"🗂", @"rappels": @"✅", @"notes": @"📝", @"actus": @"📰"};
    NSDictionary *nom = @{@"meteo": @"Météo", @"previsions": @"Prévisions", @"musique": @"Musique", @"horloge": @"Horloge numérique", @"horlogeana": @"Horloge analogique", @"date": @"Date", @"mois": @"Mois",
                          @"photo": @"Photo", @"batterie": @"Batterie", @"stockage": @"Stockage", @"memoire": @"Mémoire (RAM)", @"lune": @"Lune", @"decompte": @"Nouvel An", @"calendrier": @"Calendrier", @"rappels": @"Rappels", @"notes": @"Notes", @"actus": @"Actualités"};
    if ([t isEqualToString:@"apps"]) return [NSString stringWithFormat:@"📱  %@", @"Suggestions de Siri"];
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

// ---------- icones meteo dessinees facon iOS 18 (repere 100 x 100) ----------
static void MWCloud(CGFloat x, CGFloat y, CGFloat k, UIColor *color) {
    [color setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x, y + 22 * k, 70 * k, 28 * k) cornerRadius:14 * k] fill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x + 11 * k, y + 10 * k, 30 * k, 30 * k)] fill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x + 27 * k, y, 36 * k, 36 * k)] fill];
}

static UIImage *MWWeatherImage(int code, BOOL day) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(100, 100), NO, 3.0);
    UIColor *white = [UIColor whiteColor], *grey = [UIColor colorWithRed:0.76 green:0.82 blue:0.90 alpha:1.0];
    if (code <= 2) {   // soleil ou lune, seul ou derriere le nuage
        CGRect r = code == 0 ? CGRectMake(20, 20, 60, 60) : CGRectMake(48, 8, 44, 44);
        [(day ? [UIColor colorWithRed:1.0 green:0.80 blue:0.12 alpha:1.0] : [UIColor colorWithRed:0.90 green:0.92 blue:1.0 alpha:1.0]) setFill];
        [[UIBezierPath bezierPathWithOvalInRect:r] fill];
    }
    if (code == 3 || code >= 95) MWCloud(30, 8, 0.9, grey);
    BOOL wet = code >= 45;
    if (code > 0) MWCloud(8, wet ? 18 : 34, 1.1, white);
    UIColor *blue = [UIColor colorWithRed:0.55 green:0.85 blue:1.0 alpha:1.0];
    if (code >= 95) {
        [[UIColor colorWithRed:1.0 green:0.80 blue:0.12 alpha:1.0] setFill];
        UIBezierPath *b = [UIBezierPath bezierPath];
        [b moveToPoint:CGPointMake(50, 68)]; [b addLineToPoint:CGPointMake(38, 86)]; [b addLineToPoint:CGPointMake(47, 86)];
        [b addLineToPoint:CGPointMake(42, 100)]; [b addLineToPoint:CGPointMake(60, 79)]; [b addLineToPoint:CGPointMake(50, 79)];
        [b addLineToPoint:CGPointMake(57, 68)]; [b closePath]; [b fill];
    } else if (code == 45 || code == 48) {
        [grey setFill];
        for (int i = 0; i < 2; i++) [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(16 + i * 8, 78 + i * 11, 62, 5) cornerRadius:2.5] fill];
    } else if (wet) {
        BOOL snow = (code >= 71 && code <= 77) || code == 85 || code == 86;
        [(snow ? white : blue) setFill];
        for (int i = 0; i < 3; i++) {
            CGRect d = snow ? CGRectMake(24 + i * 21, 80, 9, 9) : CGRectMake(27 + i * 20, 78, 6, 17);
            [[UIBezierPath bezierPathWithRoundedRect:d cornerRadius:d.size.width / 2.0] fill];
        }
    }
    UIImage *im = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return im;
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

@interface MWPage : NSObject
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, weak) UIView *host;
@property (nonatomic, strong) NSMutableArray *widgets;
@property (nonatomic, strong) UIButton *plusButton;
@end

@implementation MWPage
@end

@interface NSObject (MWOpen)
- (void)openApp:(UIButton *)b;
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
@property (nonatomic, strong) UIView *handleBR;
@property (nonatomic, strong) UIView *handleTL;
@property (nonatomic, strong) CAShapeLayer *ringTrack;
@property (nonatomic, strong) CAShapeLayer *ringProgress;
@property (nonatomic, assign) NSInteger grid;            // nombre de colonnes dans lequel col/row sont exprimes
@property (nonatomic, strong) NSMutableDictionary *pos;  // position memorisee par orientation : @"4" / @"5"
@property (nonatomic, strong) NSArray *tracked;        // vues du contenu (mises a l'echelle avec le widget)
@property (nonatomic, strong) NSArray *baseFrames;
@property (nonatomic, strong) NSArray *baseSizes;
@property (nonatomic, assign) BOOL lockMode;          // widget de l'ecran verrouille
@property (nonatomic, assign) NSInteger lockSize;     // 0..4 : les 5 tailles de l'esquisse
@property (nonatomic, strong) NSArray *lockDevs;
@property (nonatomic, strong) CALayer *lockBox;
@property (nonatomic, assign) CGFloat progress;
@property (nonatomic, strong) UILabel *lockName;
- (void)lockLayout;
- (void)appsLayout;
- (void)newsLayout;
- (void)wideLayout;
- (instancetype)initWithType:(NSString *)type col:(NSInteger)col row:(NSInteger)row up:(NSInteger)up down:(NSInteger)down left:(NSInteger)left right:(NSInteger)right;
- (void)applyInfo:(NSDictionary *)info stale:(BOOL)stale;
- (void)showStatus:(NSString *)s;
- (void)refresh;
- (void)applyPhoto;
- (void)prime;
- (void)setEditing:(BOOL)e;
@end

static void MWFetch(NSUInteger idx, NSString *lastErr);

@interface MWManager : NSObject <UIGestureRecognizerDelegate>
- (void)widgetLongPress:(UILongPressGestureRecognizer *)g;
- (void)widgetTap:(UITapGestureRecognizer *)g;
- (void)widgetPan:(UIPanGestureRecognizer *)g;
- (void)handlePan:(UIPanGestureRecognizer *)g;
- (void)deleteTapped:(UIButton *)b;
- (void)plusTapped:(UIButton *)b;
- (void)musicTapped:(UIButton *)b;
- (void)pickTapped:(UIButton *)b;
- (void)typeSwitched:(UISwitch *)sw;
- (void)rowHold:(UILongPressGestureRecognizer *)g;
- (void)openGallery;
- (void)homeSize:(UIButton *)b;
- (void)pushSwitched:(UISwitch *)sw;
- (void)photoTapped:(UIButton *)b;
- (void)dismissGallery;
- (void)dismissPicker;
- (void)tick:(NSTimer *)t;
- (void)musicTick:(NSTimer *)t;
- (void)fastTick:(NSTimer *)t;
- (void)battChanged;
@end

static void MWEnterEditing(void);
static void MWExitEditing(void);
static void MWDismissGallery(void);
static void MWHeal(void);
static void MWHomeInstall(UIView *list);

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
    self.up = MAX(0, MIN(3, up));
    self.down = MAX(0, MIN(3, down));
    self.left = MAX(0, MIN(3, left));
    self.right = MAX(0, MIN(3, right));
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
    } else if ([type isEqualToString:@"apps"]) {
        [self setGradFrom:[UIColor colorWithWhite:0.97 alpha:0.82] to:[UIColor colorWithWhite:0.93 alpha:0.82]];   // carte claire facon Siri
        self.cityLabel.hidden = self.tempLabel.hidden = self.iconLabel.hidden = YES;
        self.condLabel.hidden = self.hiloLabel.hidden = self.statusLabel.hidden = YES;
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
        [self setGradFrom:[UIColor whiteColor] to:[UIColor whiteColor]];
        w1 = [UIColor colorWithWhite:0.08 alpha:1.0];
        w2 = [UIColor colorWithWhite:0.15 alpha:0.9];
        w3 = [UIColor colorWithWhite:0.3 alpha:0.7];
        self.cityLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.tempLabel.frame = CGRectMake(20, 38, 130, 72);
        self.tempLabel.font = [UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:60] ?: MWSysFont(54, 0.4);
        self.tempLabel.textAlignment = NSTextAlignmentCenter;
        self.tempLabel.adjustsFontSizeToFitWidth = YES;
        self.tempLabel.minimumScaleFactor = 0.6;
    } else if ([type isEqualToString:@"horlogeana"]) {
        // proposition 2 : horloge analogique (cadran blanc, chiffres, trotteuse orange)
        [self setGradFrom:MWRGB(0.12, 0.12, 0.13) to:MWRGB(0.07, 0.07, 0.08)];
        self.cityLabel.hidden = YES;
        self.tempLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        CAShapeLayer *face = [CAShapeLayer layer];
        face.bounds = CGRectMake(0, 0, kMWBaseW, kMWBaseH);
        face.position = CGPointMake(kMWBaseW / 2.0, kMWBaseH / 2.0);
        face.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(85 - 64, 74 - 64, 128, 128)].CGPath;
        face.fillColor = [UIColor colorWithWhite:0.98 alpha:1.0].CGColor;
        for (int n = 1; n <= 12; n++) {
            CATextLayer *t = [CATextLayer layer];
            t.string = [NSString stringWithFormat:@"%d", n];
            t.font = (__bridge CFTypeRef)@"HelveticaNeue-Medium";
            t.fontSize = 15;
            t.alignmentMode = kCAAlignmentCenter;
            t.foregroundColor = [UIColor colorWithWhite:0.1 alpha:1.0].CGColor;
            t.contentsScale = [UIScreen mainScreen].scale;
            double a = n * M_PI / 6.0;
            t.bounds = CGRectMake(0, 0, 26, 18);
            t.position = CGPointMake(85 + 49.0 * sin(a), 74 - 49.0 * cos(a));
            [face addSublayer:t];
        }
        double hw[3] = {4.0, 3.2, 1.4}, hl[3] = {32.0, 48.0, 54.0};
        NSString *hn[3] = {@"h", @"m", @"s"};
        for (int k = 0; k < 3; k++) {
            CAShapeLayer *hd = [CAShapeLayer layer];
            hd.name = hn[k];
            hd.bounds = CGRectMake(0, 0, hw[k], hl[k]);
            hd.anchorPoint = CGPointMake(0.5, 1.0);
            hd.position = CGPointMake(85, 74);
            hd.path = [UIBezierPath bezierPathWithRoundedRect:hd.bounds cornerRadius:hw[k] / 2.0].CGPath;
            hd.fillColor = (k == 2 ? MWRGB(1.0, 0.58, 0.0) : [UIColor colorWithWhite:0.1 alpha:1.0]).CGColor;
            [face addSublayer:hd];
        }
        CAShapeLayer *dot = [CAShapeLayer layer];
        dot.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(85 - 3.5, 74 - 3.5, 7, 7)].CGPath;
        dot.fillColor = MWRGB(1.0, 0.58, 0.0).CGColor;
        [face addSublayer:dot];
        self.ringTrack = face;
        [self.layer addSublayer:face];
    } else if ([type isEqualToString:@"batterie"]) {
        // style iPhone : anneau + icone telephone en haut a gauche, gros pourcentage en bas a gauche
        [self setGradFrom:MWRGB(0.13, 0.13, 0.14) to:MWRGB(0.09, 0.09, 0.10)];
        w1 = [UIColor colorWithWhite:0.08 alpha:1.0];
        w2 = [UIColor colorWithWhite:0.15 alpha:0.9];
        w3 = [UIColor colorWithWhite:0.3 alpha:0.7];
        [self setupRingWithColor:MWRGB(0.20, 0.20, 0.22)];
        UIBezierPath *bp = [UIBezierPath bezierPathWithArcCenter:CGPointMake(46, 46) radius:31 startAngle:-M_PI_2 endAngle:(3.0 * M_PI_2) clockwise:YES];
        self.ringTrack.path = bp.CGPath;
        self.ringProgress.path = bp.CGPath;
        self.ringTrack.lineWidth = 7.0;
        self.ringProgress.lineWidth = 7.0;
        self.ringTrack.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
        CAShapeLayer *phn = [CAShapeLayer layer];
        BOOL isPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);   // iPad -> icone iPad, sinon icone telephone
        if (isPad) {
            UIBezierPath *ip = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(32, 28, 28, 36) cornerRadius:4.0];
            [ip appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(44.2, 57.2, 3.6, 3.6)]];   // bouton Home
            phn.path = ip.CGPath;
        } else {
            phn.path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(36, 31, 20, 30) cornerRadius:4.5].CGPath;
        }
        phn.fillColor = [UIColor clearColor].CGColor;
        phn.strokeColor = [UIColor colorWithWhite:0.15 alpha:0.9].CGColor;
        phn.lineWidth = 1.7;
        phn.name = @"phn";
        [self.ringTrack addSublayer:phn];
        self.cityLabel.hidden = YES;
        self.condLabel.hidden = YES;
        self.tempLabel.frame = CGRectMake(14, 88, 146, 54);
        self.tempLabel.font = MWSysFont(46, -0.2);
        self.tempLabel.textAlignment = NSTextAlignmentLeft;
        self.tempLabel.adjustsFontSizeToFitWidth = YES;
        self.tempLabel.minimumScaleFactor = 0.6;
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
        [self setGradFrom:MWRGB(0.46, 0.14, 0.22) to:MWRGB(0.13, 0.05, 0.10)];
        self.tempLabel.hidden = YES;
        self.iconLabel.hidden = YES;
        self.hiloLabel.hidden = YES;
        self.statusLabel.hidden = YES;
        self.artView = [[UIImageView alloc] initWithFrame:CGRectMake(12, 12, 62, 62)];
        self.artView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
        self.artView.layer.cornerRadius = 11.0;
        self.artView.layer.masksToBounds = YES;
        self.artView.contentMode = UIViewContentModeScaleAspectFill;
        [self addSubview:self.artView];
        [extra addObject:self.artView];
        self.cityLabel.frame = CGRectMake(82, 12, 78, 38);
        self.cityLabel.numberOfLines = 2;
        self.cityLabel.adjustsFontSizeToFitWidth = NO;
        self.cityLabel.font = [UIFont boldSystemFontOfSize:13];
        self.cityLabel.text = MWL(@"Musique");
        self.condLabel.frame = CGRectMake(82, 54, 78, 16);
        self.condLabel.font = [UIFont systemFontOfSize:11];
        self.condLabel.text = MWL(@"Rien en lecture");
        self.prevBtn = [self makeMusicButton:0 frame:CGRectMake(20, 96, 38, 38) tag:1];
        self.playBtn = [self makeMusicButton:1 frame:CGRectMake(64, 94, 42, 42) tag:2];
        self.nextBtn = [self makeMusicButton:3 frame:CGRectMake(112, 96, 38, 38) tag:3];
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
    self.delButton.frame = CGRectMake(6, 6, 28, 28);
    self.delButton.backgroundColor = [UIColor colorWithWhite:0.55 alpha:0.9];
    self.delButton.layer.cornerRadius = 14.0;
    [self.delButton setTitle:@"\u2212" forState:UIControlStateNormal];
    [self.delButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.delButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [self.delButton addTarget:gMgr action:@selector(deleteTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.delButton.hidden = YES;
    [self addSubview:self.delButton];

    // poignees d'angle pour agrandir : bas droite (1) et haut gauche (2)
    self.handleBR = [self makeHandle:YES tag:901];
    // plus de poignee en haut a gauche : une seule poignee, en bas a droite (comme iOS 18)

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
    self.delButton.frame = CGRectMake(6, 6, 28, 28);
    self.handleBR.frame = CGRectMake(W - 44, H - 44, 44, 44);
    self.handleTL.frame = CGRectMake(0, 0, 44, 44);
    [self lockLayout];
    [CATransaction commit];
    if ([self.type isEqualToString:@"mois"] && fabs(self.curScale - s) > 0.02) {
        self.curScale = s;
        [self refresh];
    }
    self.curScale = s;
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
        self.iconLabel.text = @"";
        UIImageView *sky = (UIImageView *)[self.iconLabel viewWithTag:77];
        if (!sky) {
            sky = [[UIImageView alloc] initWithFrame:self.iconLabel.bounds];
            sky.tag = 77;
            sky.contentMode = UIViewContentModeScaleAspectFit;
            sky.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self.iconLabel addSubview:sky];
        }
        sky.image = MWWeatherImage(code, day);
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
            double dur = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue];
            double el = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
            NSDate *ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
            if ([ts isKindOfClass:[NSDate class]]) el += -[ts timeIntervalSinceNow] * rate.doubleValue;
            w.progress = dur > 0 ? (CGFloat)MAX(0.0, MIN(1.0, el / dur)) : 0;
            [w lockLayout];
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

// formats long et grand des autres widgets : le contenu occupe toute la place
- (void)wideLayout {
    if ([self.type isEqualToString:@"mois"] || [self.type isEqualToString:@"photo"] || [self.type hasPrefix:@"horloge"] || [self.type hasPrefix:@"app:"]) return;
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height, p = 20.0;
    BOOL big = H >= 250.0;
    CGFloat ts = big ? 28.0 : 18.0, vs = H * (big ? 0.30 : 0.38);
    self.cityLabel.font = MWSysFont(ts, 0.3);
    self.cityLabel.frame = CGRectMake(p, 12, W - 2 * p - 60, ts * 1.3);
    if (!self.bodyLabel.hidden) {
        self.bodyLabel.font = [self.bodyLabel.font fontWithSize:big ? 26.0 : 15.0];
        self.bodyLabel.frame = CGRectMake(p, 20 + ts, W - 2 * p, H - 30 - ts);
        return;
    }
    if (self.ringProgress) {   // anneau a gauche, detail a droite
        CGFloat s = MIN(W / kMWBaseW, H / kMWBaseH);
        s = MAX(0.8, MIN(2.6, s));
        CGFloat dx = p - (W / 2.0 - 45.0 * s);
        CGPoint c = CGPointMake(W / 2.0 + dx, H / 2.0);
        self.ringTrack.position = c;
        self.ringProgress.position = c;
        self.tempLabel.frame = CGRectOffset(self.tempLabel.frame, dx, 0);
        self.condLabel.frame = CGRectMake(W * 0.5, H * 0.45, W * 0.5 - p, 30);
        return;
    }
    self.tempLabel.font = MWSysFont(vs, -0.3);
    self.tempLabel.textAlignment = NSTextAlignmentLeft;
    self.tempLabel.frame = CGRectMake(p, H * 0.28, W * 0.48, vs * 1.2);
    self.iconLabel.font = [UIFont systemFontOfSize:vs * 0.8];
    self.iconLabel.frame = CGRectMake(W - p - vs, 12, vs, vs);
    NSArray *right = @[self.condLabel, self.hiloLabel, self.statusLabel];
    for (NSUInteger i = 0; i < right.count; i++) {
        UILabel *l = right[i];
        l.font = [l.font fontWithSize:(big ? 26.0 : 16.0) - i * 2.0];
        l.textAlignment = NSTextAlignmentRight;
        l.frame = CGRectMake(W * 0.45, H - p - (3 - i) * (big ? 36.0 : 22.0), W * 0.55 - p, big ? 34.0 : 21.0);
    }
}

// mise en page iPadOS 18 (unites de l'esquisse : 340x314, 700x494, 700x404)
- (void)lockLayout {
    NSInteger z = self.lockSize;
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGFloat k = W / (z == 0 ? 340.0 : 700.0);
    UIButton *size = (UIButton *)[self viewWithTag:881];
    if (size) {
        size.frame = CGRectMake(W - 58.0, 6.0, 52.0, 30.0);
        [size setTitle:[NSString stringWithFormat:@"%d×%d", (int)(self.left + self.right + 1), (int)(self.up + self.down + 1)] forState:UIControlStateNormal];
        [self bringSubviewToFront:size];
    }
    BOOL music = [self.type isEqualToString:@"musique"], batt = [self.type isEqualToString:@"batterie"];
    {   // la forme suit la taille du widget (accueil et verrouillage)
        z = (MIN(W, H) >= 250.0 && (music || self.lockDevs.count > 1)) ? 1 : 0;
        k = MIN(W / (z ? 480.0 : 340.0), H / (z ? 494.0 : 314.0));
    }
    self.layer.cornerRadius = 36.0;
    if ([self.type isEqualToString:@"apps"]) { [self appsLayout]; return; }
    if ([self.type isEqualToString:@"actus"]) { [self newsLayout]; return; }
    if (!music && !batt) {
        if (W > H * 2.0 || MIN(W, H) >= 250.0) [self wideLayout];
        return;
    }
    BOOL wide = (W > H * 2.0);
    if (wide) { z = batt ? 2 : 0; k = batt ? MIN(W / 700.0, H / 300.0) : H / 314.0; }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self.lockBox removeFromSuperlayer];
    self.lockBox = [CALayer layer];
    self.lockBox.frame = self.bounds;
    [self.layer addSublayer:self.lockBox];
    if (music) {
        CGFloat m = MAX(8.0, H * 0.06), b = MIN(58.0, MIN(H * 0.24, W * 0.2)), fs = MIN(28.0, MAX(12.0, H * 0.085));
        self.artView.frame = self.bounds;
        self.artView.contentMode = UIViewContentModeScaleAspectFill;
        self.artView.clipsToBounds = YES;
        self.artView.layer.cornerRadius = 0;
        [self bringSubviewToFront:self.artView];
        [self.layer addSublayer:self.lockBox];   // au-dessus de la pochette
        if (!self.artView.image) {               // pas de pochette : fond colore et note
            CAGradientLayer *bg = [CAGradientLayer layer];
            bg.frame = self.bounds;
            bg.colors = @[(id)MWRGB(1.0, 0.54, 0.36).CGColor, (id)MWRGB(0.36, 0.16, 0.52).CGColor];
            [self.lockBox addSublayer:bg];
            CATextLayer *note = [CATextLayer layer];
            note.frame = CGRectMake(0, H * 0.08, W, H * 0.4);
            note.string = @"\u266B";
            note.fontSize = H * 0.3;
            note.alignmentMode = kCAAlignmentCenter;
            note.contentsScale = [UIScreen mainScreen].scale;
            [self.lockBox addSublayer:note];
        }
        CAGradientLayer *shade = [CAGradientLayer layer];
        shade.frame = self.bounds;
        shade.colors = @[(id)[UIColor clearColor].CGColor, (id)[UIColor colorWithWhite:0 alpha:0.85].CGColor];
        shade.locations = @[@0.25, @1.0];
        [self.lockBox addSublayer:shade];
        for (int i = 0; i < 2; i++) {
            CALayer *bar = [CALayer layer];
            bar.frame = CGRectMake(m, H - m - b - 7.0, (W - 2.0 * m) * (i ? self.progress : 1.0), 3.0);
            bar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:(i ? 1.0 : 0.3)].CGColor;
            [self.lockBox addSublayer:bar];
        }
        CGFloat ty = H - m - b - 10.0 - fs * 2.5;
        self.cityLabel.numberOfLines = 1;
        self.cityLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        self.cityLabel.font = [UIFont boldSystemFontOfSize:fs];
        self.cityLabel.frame = CGRectMake(m, ty, W - 2.0 * m, fs * 1.25);
        self.condLabel.font = [UIFont systemFontOfSize:fs * 0.85];
        self.condLabel.frame = CGRectMake(m, ty + fs * 1.25, W - 2.0 * m, fs * 1.2);
        self.prevBtn.hidden = self.nextBtn.hidden = NO;
        CGFloat cy = H - m - b / 2.0, side = b * 0.8;
        self.playBtn.frame = CGRectMake(W / 2.0 - b / 2.0, cy - b / 2.0, b, b);
        self.prevBtn.frame = CGRectMake(W / 2.0 - b * 1.5 - side / 2.0, cy - side / 2.0, side, side);
        self.nextBtn.frame = CGRectMake(W / 2.0 + b * 1.5 - side / 2.0, cy - side / 2.0, side, side);
        for (UIView *v in @[self.cityLabel, self.condLabel, self.prevBtn, self.playBtn, self.nextBtn]) [self bringSubviewToFront:v];
        if (size) [self bringSubviewToFront:size];
    } else {
        self.ringTrack.hidden = self.ringProgress.hidden = YES;
        self.tempLabel.hidden = self.condLabel.hidden = YES;
        BOOL one = NO;   // facon iOS 18 : toujours 4 emplacements
        for (NSUInteger i = 0; i < (one ? 1 : 4); i++) {
            NSDictionary *d = i < self.lockDevs.count ? self.lockDevs[i] : nil;
            if (!d && z == 1) break;
            double cx, cy, r;
            if (one) { cx = W / 2.0; cy = H * 0.41; r = MIN(W, H) * 0.27; }
            else if (z == 0) { cx = W * (0.28 + 0.44 * (i % 2)); cy = H * (0.28 + 0.44 * (i / 2)); r = 52.0 * k; }
            else if (z == 1) { cx = 70.0 * k; cy = H * (0.125 + 0.25 * i); r = 40.0 * k; }
            else { cx = W * (0.125 + 0.25 * i); cy = H * 0.38; r = 62.0 * k; }
            double lv = [d[@"level"] doubleValue];
            for (int p = 0; p < 2; p++) {
                if (p && !d) break;
                CAShapeLayer *ring = [CAShapeLayer layer];
                ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy) radius:r startAngle:-M_PI_2 endAngle:(3.0 * M_PI_2) clockwise:YES].CGPath;
                ring.fillColor = [UIColor clearColor].CGColor;
                ring.strokeColor = p ? (lv <= 0.2 ? MWRGB(1.0, 0.27, 0.23) : MWRGB(0.19, 0.82, 0.35)).CGColor : [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
                ring.lineWidth = r * 0.22;
                ring.lineCap = kCALineCapRound;
                if (p) ring.strokeEnd = (CGFloat)lv;
                [self.lockBox addSublayer:ring];
            }
            if (!d) continue;
            CAShapeLayer *ic = [self batteryIcon:d[@"kind"] cx:0 cy:0];
            ic.strokeColor = [UIColor whiteColor].CGColor;
            ic.position = CGPointMake(cx, cy);
            ic.transform = CATransform3DMakeScale(r / 22.0, r / 22.0, 1.0);
            [self.lockBox addSublayer:ic];
            if (z == 0 && !one) continue;
            NSString *pct = [NSString stringWithFormat:@"%d %%", (int)lround(lv * 100.0)];
            CGRect fp = z == 1 ? CGRectMake(W - 190.0 * k, cy - 24.0 * k, 160.0 * k, 48.0 * k) : CGRectMake(cx - 80.0 * k, cy + r + (one ? 14.0 : 30.0) * k, 160.0 * k, 52.0 * k);
            CGRect fn = z == 1 ? CGRectMake(140.0 * k, cy - 18.0 * k, W - 340.0 * k, 38.0 * k) : CGRectMake(cx - 80.0 * k, CGRectGetMaxY(fp), 160.0 * k, 30.0 * k);
            for (int t = 0; t < (one ? 1 : 2); t++) {
                CATextLayer *tx = [CATextLayer layer];
                tx.frame = t ? fn : fp;
                tx.string = t ? (d[@"name"] ?: @"") : pct;
                tx.font = (__bridge CFTypeRef)@"HelveticaNeue";
                tx.fontSize = (t ? (z == 1 ? 28.0 : 21.0) : (z == 1 ? 36.0 : 40.0)) * k;
                tx.alignmentMode = (z == 2 || one) ? kCAAlignmentCenter : (t ? kCAAlignmentLeft : kCAAlignmentRight);
                tx.truncationMode = kCATruncationEnd;
                tx.foregroundColor = [UIColor colorWithWhite:1.0 alpha:(t ? 0.7 : 1.0)].CGColor;
                tx.contentsScale = [UIScreen mainScreen].scale;
                [self.lockBox addSublayer:tx];
            }
        }
    }
    [self bringSubviewToFront:self.delButton];
    [self bringSubviewToFront:self.handleBR];
    [CATransaction commit];
}

// actualites facon iOS 18 : titre rouge, articles separes, image a droite
- (void)newsLayout {
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    self.cityLabel.hidden = YES;
    self.bodyLabel.hidden = YES;
    [self setGradFrom:[UIColor whiteColor] to:[UIColor whiteColor]];
    NSString *sig = [NSString stringWithFormat:@"%.0f %.0f %p", W, H, (__bridge void *)gNews];
    UIView *old = [self viewWithTag:884];
    if ([old.accessibilityIdentifier isEqualToString:sig]) return;
    [old removeFromSuperview];
    UIView *box = [[UIView alloc] initWithFrame:self.bounds];
    box.tag = 884;
    box.userInteractionEnabled = NO;
    box.accessibilityIdentifier = sig;
    CGFloat p = 14.0;
    UIColor *red = MWRGB(1.0, 0.18, 0.33);
    UILabel *head = [[UILabel alloc] initWithFrame:CGRectMake(p, 10, W - 2 * p, 22)];
    head.text = MWL(@"Actualités");
    head.textColor = red;
    head.font = [UIFont boldSystemFontOfSize:17];
    [box addSubview:head];
    NSUInteger rows = MIN(gNews.count, (NSUInteger)MAX(1, (int)((H - 40.0) / 64.0)));
    CGFloat rh = rows ? (H - 40.0) / rows : H - 40.0;
    if (!rows) {
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(p, 40, W - 2 * p, H - 50)];
        l.text = MWL(@"Chargement...");
        l.textColor = [UIColor grayColor];
        l.textAlignment = NSTextAlignmentCenter;
        [box addSubview:l];
    }
    for (NSUInteger i = 0; i < rows; i++) {
        CGFloat y = 38.0 + rh * i;
        UIImage *pic = W >= 250.0 ? gNews[i][@"i"] : nil;
        CGFloat side = pic ? MIN(rh - 12.0, 72.0) : 0.0;
        CGFloat tw = W - 2 * p - (pic ? side + 10.0 : 0.0);
        UILabel *src = [[UILabel alloc] initWithFrame:CGRectMake(p, y + 2, tw, 14)];
        src.text = @"franceinfo";
        src.textColor = [UIColor grayColor];
        src.font = [UIFont boldSystemFontOfSize:11];
        [box addSubview:src];
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(p, y + 16, tw, rh - 18)];
        l.text = gNews[i][@"t"];
        l.numberOfLines = MAX(1, (int)((rh - 18.0) / 18.0));
        l.textColor = [UIColor blackColor];
        l.font = [UIFont boldSystemFontOfSize:14];
        [box addSubview:l];
        if (pic) {
            UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(W - p - side, y + 6, side, side)];
            iv.image = pic;
            iv.contentMode = UIViewContentModeScaleAspectFill;
            iv.clipsToBounds = YES;
            iv.layer.cornerRadius = 8.0;
            [box addSubview:iv];
        }
        if (i) {
            UIView *line = [[UIView alloc] initWithFrame:CGRectMake(p, y - 1, W - 2 * p, 0.5)];
            line.backgroundColor = [UIColor colorWithWhite:0.8 alpha:1.0];
            [box addSubview:line];
        }
    }
    [self addSubview:box];
    [self bringSubviewToFront:self.delButton];
    [self bringSubviewToFront:self.handleBR];
}

// « Apps frequentes » : 4 apps en petit, 8 en grand ; un toucher ouvre l'app (apres le code)
// facon Siri : les dernieres apps utilisees, completees par les apps courantes
static NSArray *MWSuggestedApps(void) {
    NSMutableArray *ids = [NSMutableArray array];
    @try {
        Class c = NSClassFromString(@"SBAppSwitcherModel");
        SEL sh = NSSelectorFromString(@"sharedInstance"), list = NSSelectorFromString(@"mainSwitcherDisplayItems");
        id m = [c respondsToSelector:sh] ? ((id (*)(id, SEL))objc_msgSend)(c, sh) : nil;
        if ([m respondsToSelector:list]) {
            for (id it in (NSArray *)((id (*)(id, SEL))objc_msgSend)(m, list)) {
                NSString *b = [it valueForKey:@"displayIdentifier"];
                if (b && MWSBApp(b) && ![ids containsObject:b]) [ids addObject:b];
                if (ids.count >= 8) break;
            }
        }
    } @catch (...) {}
    for (NSString *b in @[@"com.apple.MobileSMS", @"com.apple.mobilesafari", @"com.apple.mobileslideshow", @"com.apple.Music",
                          @"com.apple.mobilemail", @"com.apple.mobilenotes", @"com.apple.Preferences", @"com.apple.mobilecal"]) {
        if (MWSBApp(b) && ![ids containsObject:b]) [ids addObject:b];
    }
    return ids;
}

- (void)appsLayout {
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    NSArray *want = MWSuggestedApps();
    NSString *sig = [NSString stringWithFormat:@"%.0f %.0f %@", W, H, [want componentsJoinedByString:@","]];
    UIView *old = [self viewWithTag:880];
    if ([old.accessibilityIdentifier isEqualToString:sig]) return;   // deja a jour : evite une boucle de mise en page
    [old removeFromSuperview];
    UIView *box = [[UIView alloc] initWithFrame:self.bounds];
    box.tag = 880;
    box.accessibilityIdentifier = sig;
    // tout se calcule sur la taille reelle : rien ne depasse, a l'accueil comme verrouille
    BOOL head = H >= 280.0;
    NSUInteger cols = (W >= 600.0 || W > H * 1.5) ? 4 : 2;
    NSUInteger rows = (cols == 4 && H < 280.0) ? 1 : 2;
    NSUInteger n = cols * rows, shown = 0;
    CGFloat top = head ? 58.0 : 8.0, cw = (W - 16.0) / cols, rh = (H - top - 8.0) / rows;
    BOOL names = rh >= 90.0 && cw >= 75.0;
    CGFloat lh = names ? 24.0 : 0.0;
    CGFloat side = MAX(20.0, MIN(76.0, MIN(cw - 14.0, rh - lh - 10.0)));
    if (head) {
        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(22, 16, W - 88, 30)];
        title.text = @"SUGGESTIONS DE SIRI";
        title.textColor = [UIColor colorWithWhite:0.25 alpha:1.0];
        title.font = [UIFont systemFontOfSize:17];
        title.adjustsFontSizeToFitWidth = YES;
        [box addSubview:title];
    }
    for (NSString *bid in want) {
        if (shown >= n) break;
        if (!MWSBApp(bid)) continue;
        CGFloat x = 8.0 + cw * (shown % cols), y = top + rh * (shown / cols) + MAX(0.0, (rh - side - lh) / 2.0);
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(x + (cw - side) / 2.0, y, side, side);
        [b setImage:MWAppIcon(bid) forState:UIControlStateNormal];
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
        b.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
        b.accessibilityIdentifier = bid;
        [b addTarget:gLock action:@selector(openApp:) forControlEvents:UIControlEventTouchUpInside];
        [box addSubview:b];
        if (names) {
            UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(x + 2.0, y + side + 4.0, cw - 4.0, 20)];
            l.text = MWAppName(bid);
            l.textColor = [UIColor colorWithWhite:0.05 alpha:1.0];
            l.font = [UIFont systemFontOfSize:14];
            l.adjustsFontSizeToFitWidth = YES;
            l.minimumScaleFactor = 0.7;
            l.textAlignment = NSTextAlignmentCenter;
            [box addSubview:l];
        }
        shown++;
    }
    [self addSubview:box];
    [self bringSubviewToFront:self.delButton];
    [self bringSubviewToFront:[self viewWithTag:881]];
}

// 1 appareil : un grand anneau + gros pourcentage. Plusieurs appareils connectes : une grille d'anneaux avec leurs icones.
- (void)showBatteryDevices:(NSArray *)devs {
    self.lockDevs = devs;
    [self lockLayout];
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
            if ([sv.type isEqualToString:@"actus"]) [sv setNeedsLayout];
        });
    });
}

- (void)refresh {
    @try {
        NSDate *now = [NSDate date];
        NSLocale *fr = [NSLocale currentLocale];
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        f.locale = fr;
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
            self.cityLabel.textColor = MWRGB(1.0, 0.23, 0.19);   // jour en rouge, comme le widget Calendrier d'iOS 18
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
            self.tempLabel.text = lv < 0 ? @"--%" : [NSString stringWithFormat:@"%d%%", (int)lroundf(lv * 100.0f)];
            BOOL chg = (d.batteryState == UIDeviceBatteryStateCharging || d.batteryState == UIDeviceBatteryStateFull);
            NSString *etat = d.batteryState == UIDeviceBatteryStateFull ? MWL(@"Chargée") : (chg ? [@"⚡️ " stringByAppendingString:MWL(@"En charge")] : MWL(@"Sur batterie"));
            self.condLabel.text = [NSString stringWithFormat:@"%@ · %@", d.model, etat];
            float p = lv < 0 ? 0.0f : lv;
            self.ringProgress.strokeEnd = p;
            UIColor *col = chg ? MWRGB(0.30, 0.85, 0.39) : (p <= 0.20f ? MWRGB(1.0, 0.27, 0.23) : MWRGB(0.20, 0.20, 0.22));
            self.ringProgress.strokeColor = col.CGColor;
            NSMutableArray *devs = [NSMutableArray array];
            BOOL pad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
            [devs addObject:@{@"kind": (pad ? @"pad" : @"phone"), @"level": @(p), @"chg": @(chg), @"name": d.model}];
            for (NSDictionary *bt in MWBTDevices()) {
                BOOL watch = ([[bt[@"name"] lowercaseString] rangeOfString:@"watch"].location != NSNotFound);
                [devs addObject:@{@"kind": (watch ? @"watch" : @"head"), @"level": @([bt[@"level"] intValue] / 100.0), @"chg": @NO, @"name": bt[@"name"]}];
            }
            [self showBatteryDevices:devs];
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

- (void)setEditing:(BOOL)e {
    self.delButton.hidden = !e;
    self.handleBR.hidden = !e;
    self.handleTL.hidden = YES;
    UIButton *size = (UIButton *)[self viewWithTag:881];
    size.hidden = !e;
    [self setNeedsLayout];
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

static NSMutableArray *gLockWidgets = nil;   // widgets de l'ecran verrouille

static void MWEachWidget(void (^blk)(MWWidgetView *w)) {
    for (MWWidgetView *w in [gLockWidgets copy]) blk(w);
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
static NSInteger MWCols(UIView *lv) { return lv.bounds.size.width > 900.0 ? 5 : 4; }
static CGFloat MWCellW(UIView *lv) { return lv.bounds.size.width / (CGFloat)MWCols(lv); }
// iPad : 4 colonnes x 5 lignes en portrait, 5 x 4 en paysage
static NSInteger MWMaxRows(UIView *lv) { return MWCols(lv) == 5 ? 4 : 5; }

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

// cases occupees par un widget : colonnes c0..c1, lignes r0..r1 (recadrees dans la grille)
static void MWFoot(MWWidgetView *w, UIView *lv, NSInteger *c0, NSInteger *r0, NSInteger *c1, NSInteger *r1) {
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    *c0 = MAX(0, w.col - w.left);
    *c1 = MIN(cols - 1, w.col + w.right);
    *r0 = MAX(0, w.row - w.up);
    *r1 = MIN(rows - 1, w.row + w.down);
    if (*c1 < *c0) *c1 = *c0;
    if (*r1 < *r0) *r1 = *r0;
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

// rotation : les widgets se replacent comme des icones d'apps (ordre de lecture conserve, sans chevauchement)
static void MWOrient(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv || lv.bounds.size.width < 50.0) return;
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    BOOL changed = NO;
    for (MWWidgetView *w in pg.widgets) {
        if (w.grid == 0) w.grid = cols;   // widget qui vient d'etre ajoute
        if (w.grid != cols) changed = YES;
    }
    if (!changed) return;
    NSArray *order = [pg.widgets sortedArrayUsingComparator:^NSComparisonResult(MWWidgetView *a, MWWidgetView *b) {
        return [@(a.row * a.grid + a.col) compare:@(b.row * b.grid + b.col)];
    }];
    BOOL occ[64] = {NO};
    for (MWWidgetView *w in order) {
        NSInteger nw = MIN(w.left + w.right + 1, cols), nh = MIN(w.up + w.down + 1, rows);
        NSInteger wantC, wantR;
        if (!w.pos) w.pos = [NSMutableDictionary dictionary];
        w.pos[[@(w.grid) stringValue]] = @[@(w.col), @(w.row)];
        NSArray *memo = w.pos[[@(cols) stringValue]];
        if (memo.count == 2) {
            wantC = [memo[0] integerValue] - w.left;
            wantR = [memo[1] integerValue] - w.up;
        } else {
            NSInteger i = MAX(0, (w.row - w.up) * w.grid + (w.col - w.left));
            wantC = i % cols;
            wantR = i / cols;
        }
        wantC = MAX(0, MIN(wantC, cols - nw));
        wantR = MAX(0, MIN(wantR, rows - nh));
        // case libre la plus proche de la position voulue
        NSInteger bestC = wantC, bestR = wantR, best = NSIntegerMax;
        for (NSInteger r = 0; r + nh <= rows; r++) {
            for (NSInteger c = 0; c + nw <= cols; c++) {
                BOOL ok = YES;
                for (NSInteger y = r; y < r + nh; y++)
                    for (NSInteger x = c; x < c + nw; x++)
                        if (occ[y * cols + x]) ok = NO;
                NSInteger d = labs((long)(r - wantR)) * cols + labs((long)(c - wantC));
                if (ok && d < best) { best = d; bestC = c; bestR = r; }
            }
        }
        for (NSInteger y = bestR; y < bestR + nh; y++)
            for (NSInteger x = bestC; x < bestC + nw; x++) occ[y * cols + x] = YES;
        w.col = bestC + w.left;
        w.row = bestR + w.up;
        w.grid = cols;
    }
}

// ou va l'icone numero i : i-eme case libre ; les icones en trop (page pleine) vont sur les cases des widgets
static NSUInteger MWMappedIndex(MWPage *pg, NSUInteger i) {
    UIView *lv = pg.host;
    if (!lv) return i;
    MWOrient(pg);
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
    @try {
        if ([lv respondsToSelector:@selector(layoutIconsNow)]) {
            [UIView animateWithDuration:0.25 animations:^{ [(SBIconListView *)lv layoutIconsNow]; }];
        } else {
            [lv setNeedsLayout];
        }
    } @catch (...) {}
}

// le widget remplit ses cases en gardant une marge : il ne touche jamais une icone
static void MWLayout(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv || !pg.widgets.count) return;
    if (lv.bounds.size.width < 50.0) return;   // liste de taille nulle : les widgets s'ecrasent, on ne place rien
    MWOrient(pg);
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
                NSMutableDictionary *dd = [NSMutableDictionary dictionaryWithDictionary:@{@"page": k, @"type": w.type, @"col": @(w.col), @"row": @(w.row),
                                 @"up": @(w.up), @"down": @(w.down), @"left": @(w.left), @"right": @(w.right)}];
                if (w.photoPath.length) dd[@"photo"] = w.photoPath;
                if (w.grid) {
                    if (!w.pos) w.pos = [NSMutableDictionary dictionary];
                    w.pos[[@(w.grid) stringValue]] = @[@(w.col), @(w.row)];
                    dd[@"grid"] = @(w.grid);
                    dd[@"pos"] = [w.pos copy];
                }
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
                NSInteger page = 0, col = 0, row = 0, up = 0, down = 0, left = 0, right = 0;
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
                }
                if (![t isKindOfClass:[NSString class]] || (![MWAllTypes() containsObject:t] && ![t hasPrefix:@"app:"])) continue;
                NSMutableArray *seen = perPage[@(page)];
                if (!seen) { seen = [NSMutableArray array]; perPage[@(page)] = seen; }
                if (([seen containsObject:t] && ![t isEqualToString:@"photo"]) || seen.count >= kMWMax) continue;
                [seen addObject:t];
                NSMutableDictionary *nd = [NSMutableDictionary dictionaryWithDictionary:@{@"page": @(page), @"type": t, @"col": @(col), @"row": @(row), @"up": @(up), @"down": @(down), @"left": @(left), @"right": @(right)}];
                if (photo) nd[@"photo"] = photo;
                if ([e isKindOfClass:[NSDictionary class]]) {
                    if (e[@"grid"]) nd[@"grid"] = e[@"grid"];
                    if ([e[@"pos"] isKindOfClass:[NSDictionary class]]) nd[@"pos"] = e[@"pos"];
                }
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

static void MWDismissPicker(void) {
    [gPicker removeFromSuperview];
    gPicker = nil;
}

static NSInteger gAddSize = 2;

static void MWAddType(MWPage *pg, NSString *type) {
    UIView *lv = pg.host;
    if (!lv || pg.widgets.count >= kMWMax) return;
    for (MWWidgetView *w in pg.widgets) { if ([w.type isEqualToString:type] && ![type isEqualToString:@"photo"]) return; }
    NSInteger cols = MWCols(lv), maxRows = MWMaxRows(lv);
    NSInteger fc = -1, fr = -1, sw = kSW[gAddSize], sh = kSH[gAddSize];
    // comme de vraies apps : refuse si les icones de la page n'auraient plus de place
    @try {
        NSInteger taken = (NSInteger)[(NSArray *)[lv valueForKey:@"icons"] count] + sw * sh;
        for (MWWidgetView *w in pg.widgets) {
            NSInteger a0, b0, a1, b1;
            MWFoot(w, lv, &a0, &b0, &a1, &b1);
            taken += (a1 - a0 + 1) * (b1 - b0 + 1);
        }
        if (taken > cols * maxRows) {
            UIAlertView *al = [[UIAlertView alloc] initWithTitle:@"Widgets" message:MWL(@"Pas assez de place : déplace des apps sur une autre page.") delegate:nil cancelButtonTitle:@"OK" otherButtonTitles:nil];
            [al show];
            return;
        }
    } @catch (...) {}
    for (NSInteger r = 0; r < maxRows && fc < 0; r++) {
        for (NSInteger c = 0; c < cols; c++) {
            if (MWRectFree(pg, nil, c, r, c + sw - 1, r + sh - 1)) { fc = c; fr = r; break; }
        }
    }
    if (fc < 0) return;
    MWWidgetView *nw = [[MWWidgetView alloc] initWithType:type col:fc row:fr up:0 down:sh - 1 left:0 right:sw - 1];
    nw.page = pg;
    [pg.widgets addObject:nw];
    [lv addSubview:nw];
    [nw setEditing:gEditing];
    MWLayout(pg);
    [nw prime];
    MWSaveAll();
    MWRelayoutIcons(pg);
    MWLog([NSString stringWithFormat:@"widget ajoute: %@ (page %ld, col %ld, ligne %ld)", type, (long)pg.index, (long)fc, (long)fr]);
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

// petite fenetre « Widgets » (bouton + du mode edition)
// Menu du bouton « Modifier » (comme iOS 26) : Ajouter un widget + Personnaliser
static void MWShowEditMenu(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv) return;
    MWDismissPicker();
    gPickerPage = pg;
    UIViewAutoresizing flex = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIView *dim = [[UIView alloc] initWithFrame:lv.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.25];
    dim.autoresizingMask = flex;
    UIButton *bg = [UIButton buttonWithType:UIButtonTypeCustom];
    bg.frame = dim.bounds;
    bg.autoresizingMask = flex;
    [bg addTarget:gMgr action:@selector(dismissPicker) forControlEvents:UIControlEventTouchUpInside];
    [dim addSubview:bg];
    CGFloat pw = MIN(300.0, lv.bounds.size.width - 40.0);
    CGFloat ph = 10.0 + 52.0 + 0.0 + 10.0;
    UIVisualEffectView *panel = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    panel.frame = CGRectMake(16, 72, pw, ph);
    panel.layer.cornerRadius = 24.0;
    panel.clipsToBounds = YES;
    UIView *tint = [[UIView alloc] initWithFrame:panel.bounds];
    tint.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.35];
    [panel.contentView addSubview:tint];
    [dim addSubview:panel];
    UIButton *add = [UIButton buttonWithType:UIButtonTypeCustom];
    add.frame = CGRectMake(10, 10, pw - 20, 52);
    add.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    add.layer.cornerRadius = 14.0;
    add.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    add.contentEdgeInsets = UIEdgeInsetsMake(0, 16, 0, 8);
    [add setTitle:MWL(@"Ajouter un widget") forState:UIControlStateNormal];
    [add setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    add.titleLabel.font = [UIFont systemFontOfSize:18];
    [add addTarget:gMgr action:@selector(openGallery) forControlEvents:UIControlEventTouchUpInside];
    [panel.contentView addSubview:add];
    if (NO) {   // facon iBlank : les cases des widgets sont toujours reservees
        UILabel *sl = [[UILabel alloc] initWithFrame:CGRectMake(20, 70, pw - 100, 52)];
        sl.text = MWL(@"Personnaliser : libérer la place");
        sl.textColor = [UIColor whiteColor];
        sl.font = [UIFont systemFontOfSize:15];
        sl.numberOfLines = 2;
        [panel.contentView addSubview:sl];
        UISwitch *sw = [[UISwitch alloc] init];
        sw.center = CGPointMake(pw - 20 - sw.bounds.size.width / 2.0, 96);
        sw.on = gPush;
        [sw addTarget:gMgr action:@selector(pushSwitched:) forControlEvents:UIControlEventValueChanged];
        [panel.contentView addSubview:sw];
    }
    [lv addSubview:dim];
    gPicker = dim;
}

// Page « tous les widgets » (comme iOS 26) : un toucher ajoute le widget, rester appuye ferme la page et laisse le placer.
static void MWShowPicker(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv) return;
    MWDismissPicker();
    gPickerPage = pg;
    NSArray *types = MWAllTypes();
    UIViewAutoresizing flex = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    UIView *dim = [[UIView alloc] initWithFrame:lv.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    dim.autoresizingMask = flex;
    UIButton *bg = [UIButton buttonWithType:UIButtonTypeCustom];
    bg.frame = dim.bounds;
    bg.autoresizingMask = flex;
    [bg addTarget:gMgr action:@selector(dismissPicker) forControlEvents:UIControlEventTouchUpInside];
    [dim addSubview:bg];

    CGFloat pw = MIN(340.0, lv.bounds.size.width - 40.0);
    CGFloat contentH = 56.0 + 26.0 + 46.0 + 5 * 32.0 + types.count * 52.0 + ([[types lastObject] hasPrefix:@"app:"] ? 32.0 : 0.0) + 12.0;
    CGFloat ph = MIN(MAX(260.0, lv.bounds.size.height - 120.0), contentH);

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
    title.text = MWL(@"Widgets");
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textAlignment = NSTextAlignmentCenter;
    [panel.contentView addSubview:title];

    UIButton *cl = [UIButton buttonWithType:UIButtonTypeCustom];
    cl.frame = CGRectMake(pw - 48, 10, 36, 36);
    cl.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
    cl.layer.cornerRadius = 18.0;
    [cl setTitle:@"\u00D7" forState:UIControlStateNormal];
    [cl setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
    cl.titleLabel.font = [UIFont systemFontOfSize:26];
    [cl addTarget:gMgr action:@selector(dismissPicker) forControlEvents:UIControlEventTouchUpInside];
    [panel.contentView addSubview:cl];

    UIScrollView *sc = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 52, pw, ph - 52)];
    sc.contentSize = CGSizeMake(pw, contentH - 52.0);
    [panel.contentView addSubview:sc];

    UIColor *blue = [UIColor colorWithRed:0.35 green:0.67 blue:1.0 alpha:1.0];
    CGFloat y = 2.0;
    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(20, y, pw - 40, 20)];
    hint.text = MWL(@"Touche pour ajouter, maintiens pour placer");
    hint.textColor = [UIColor colorWithWhite:1.0 alpha:0.6];
    hint.font = [UIFont systemFontOfSize:13];
    [sc addSubview:hint];
    y += 26.0;
    NSArray *zn = @[@"1×1", @"2×1", @"2×2", @"4×2", @"4×3"];
    for (NSInteger i = 0; i < 5; i++) {
        UIButton *zb = [UIButton buttonWithType:UIButtonTypeCustom];
        zb.frame = CGRectMake(14 + i * (pw - 28) / 5.0, y, (pw - 28) / 5.0 - 5, 34);
        zb.layer.cornerRadius = 17.0;
        zb.tag = i;
        zb.backgroundColor = i == gAddSize ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.18];
        [zb setTitleColor:i == gAddSize ? [UIColor blackColor] : [UIColor whiteColor] forState:UIControlStateNormal];
        [zb setTitle:zn[i] forState:UIControlStateNormal];
        [zb addTarget:gMgr action:@selector(homeSize:) forControlEvents:UIControlEventTouchUpInside];
        [sc addSubview:zb];
    }
    y += 46.0;
    NSDictionary *cats = @{@"meteo": @"Météo et ciel", @"musique": @"Médias", @"horloge": @"Heure et date", @"batterie": @"Appareil", @"calendrier": @"Organisation"};
    NSMutableArray *sorted = [NSMutableArray arrayWithArray:@[@"horloge", @"horlogeana", @"date", @"mois", @"decompte", @"meteo", @"previsions", @"lune", @"calendrier", @"rappels", @"notes", @"musique", @"actus", @"photo", @"batterie", @"stockage", @"memoire"]];
    for (NSString *t in types) if ([t hasPrefix:@"app:"]) [sorted addObject:t];
    types = sorted;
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
        if (cats[t]) {
            UILabel *ch = [[UILabel alloc] initWithFrame:CGRectMake(20, y, pw - 40, 28)];
            ch.text = MWL(cats[t]);
            ch.textColor = blue;
            ch.font = [UIFont boldSystemFontOfSize:17];
            [sc addSubview:ch];
            y += 32.0;
        }
        UIButton *rb = [UIButton buttonWithType:UIButtonTypeCustom];
        rb.frame = CGRectMake(14, y, pw - 28, 46);
        rb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        rb.layer.cornerRadius = 14.0;
        rb.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        rb.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 8);
        [rb setTitle:MWTypeTitle(t) forState:UIControlStateNormal];
        [rb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        rb.titleLabel.font = [UIFont systemFontOfSize:18];
        rb.accessibilityIdentifier = t;
        [rb addTarget:gMgr action:@selector(pickTapped:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:gMgr action:@selector(rowHold:)];
        lp.minimumPressDuration = 0.3;
        [rb addGestureRecognizer:lp];
        [sc addSubview:rb];
        y += 52.0;
    }
    [lv addSubview:dim];
    gPicker = dim;
}

// ---------- galerie : choisir la photo d'un widget Photo ----------
static void MWDismissGallery(void) {
    [gGallery removeFromSuperview];
    gGallery = nil;
}

// photos les plus recentes de l'iPad (pellicule et captures d'ecran)
static NSArray *MWRecentPhotos(NSUInteger limit) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = @"/var/mobile/Media/DCIM";
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *sub in [fm contentsOfDirectoryAtPath:root error:nil]) {
        NSString *dir = [root stringByAppendingPathComponent:sub];
        NSMutableArray *names = [NSMutableArray array];
        for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:nil]) {
            NSString *ext = [[f pathExtension] lowercaseString];
            if ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] || [ext isEqualToString:@"png"]) [names addObject:f];
        }
        [names sortUsingSelector:@selector(compare:)];
        NSUInteger from = names.count > limit ? names.count - limit : 0;
        for (NSUInteger i = from; i < names.count; i++) {
            NSString *full = [dir stringByAppendingPathComponent:names[i]];
            NSDate *d = [fm attributesOfItemAtPath:full error:nil][NSFileModificationDate] ?: [NSDate distantPast];
            [items addObject:@{@"p": full, @"d": d}];
        }
    }
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"d"] compare:a[@"d"]]; }];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *it in items) { if (out.count >= limit) break; [out addObject:it[@"p"]]; }
    return out;
}

static void MWShowGallery(MWWidgetView *w) {
    UIView *lv = w.page.host;
    if (!lv && w.lockMode) lv = w.superview.superview;   // page widgets
    if (!lv) return;
    MWDismissGallery();
    MWDismissPicker();
    gGalleryTarget = w;
    NSArray *paths = MWRecentPhotos(45);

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
    title.text = MWL(@"Photos");
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textAlignment = NSTextAlignmentCenter;
    [panel addSubview:title];

    UIScrollView *sc = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 54, 340, ph - 62)];
    [panel addSubview:sc];
    NSMutableArray *btns = [NSMutableArray array];
    if (!paths.count) {
        UILabel *m = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, 308, 40)];
        m.text = MWL(@"Aucune photo trouvée");
        m.textColor = [UIColor colorWithWhite:1.0 alpha:0.8];
        m.font = [UIFont systemFontOfSize:15];
        m.textAlignment = NSTextAlignmentCenter;
        [sc addSubview:m];
    }
    for (NSUInteger i = 0; i < paths.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(10 + (i % 3) * 108, (i / 3) * 108, 100, 100);
        b.backgroundColor = [UIColor colorWithWhite:0.36 alpha:1.0];
        b.layer.cornerRadius = 10.0;
        b.clipsToBounds = YES;
        b.imageView.contentMode = UIViewContentModeScaleAspectFill;
        b.titleLabel.font = [UIFont systemFontOfSize:30];
        [b setTitle:@"🖼" forState:UIControlStateNormal];
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
        b.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
        b.accessibilityIdentifier = paths[i];
        [b addTarget:gMgr action:@selector(photoTapped:) forControlEvents:UIControlEventTouchUpInside];
        [sc addSubview:b];
        [btns addObject:b];
    }
    sc.contentSize = CGSizeMake(340, ((paths.count + 2) / 3) * 108 + 8);
    [lv addSubview:dim];
    gGallery = dim;

    MWLog([NSString stringWithFormat:@"galerie: %lu photo(s)", (unsigned long)paths.count]);

    // les 9 premieres miniatures tout de suite (on voit quelque chose immediatement), les autres en arriere-plan
    NSUInteger firstN = MIN((NSUInteger)9, paths.count);
    for (NSUInteger i = 0; i < firstN; i++) {
        @autoreleasepool {
            UIImage *th = MWSquareThumb(MWLoadScaled(paths[i], 200), 100);
            UIButton *b = btns[i];
            if (th) { [b setImage:th forState:UIControlStateNormal]; [b setTitle:nil forState:UIControlStateNormal]; }
        }
    }
    __weak UIView *wd = dim;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        for (NSUInteger i = firstN; i < paths.count; i++) {
            @autoreleasepool {
                UIImage *th = MWSquareThumb(MWLoadScaled(paths[i], 200), 100);
                UIButton *b = btns[i];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gGallery && gGallery == wd && th) { [b setImage:th forState:UIControlStateNormal]; [b setTitle:nil forState:UIControlStateNormal]; }
                });
            }
        }
    });
}

@implementation MWManager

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
// donne une des cinq tailles au widget, s'il y a la place
- (BOOL)applySize:(int)n to:(MWWidgetView *)w {
    MWPage *pg = w.page;
    UIView *lv = pg.host;
    if (!lv || kSW[n] > MWCols(lv) || kSH[n] > MWMaxRows(lv)) return NO;
    if (w.left + w.right + 1 == kSW[n] && w.up + w.down + 1 == kSH[n]) return NO;
    NSInteger c0 = MAX(0, MIN(w.col - w.left, MWCols(lv) - kSW[n]));
    NSInteger r0 = MAX(0, MIN(w.row - w.up, MWMaxRows(lv) - kSH[n]));
    if (!MWRectFree(pg, w, c0, r0, c0 + kSW[n] - 1, r0 + kSH[n] - 1)) return NO;
    w.col = c0; w.row = r0; w.left = 0; w.up = 0;
    w.right = kSW[n] - 1; w.down = kSH[n] - 1;
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0.5 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ MWLayout(pg); } completion:nil];
    MWRelayoutIcons(pg);
    return YES;
}

// bouton « 2x2 » : taille suivante qui rentre
- (void)sizeButton:(UIButton *)b {
    MWWidgetView *w = (MWWidgetView *)b.superview;
    int cur = 0;
    for (int n = 0; n < 5; n++) { if (w.left + w.right + 1 == kSW[n] && w.up + w.down + 1 == kSH[n]) cur = n; }
    for (int i = 1; i < 5; i++) {
        if ([self applySize:(cur + i) % 5 to:w]) { [w setNeedsLayout]; MWSaveAll(); break; }
    }
}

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
        // cinq tailles (colonnes x lignes) : 1x1, 2x1, 2x2, 4x2, 4x3
        NSInteger wantW = w.i0left + w.i0right + 1 + dc, wantH = w.i0up + w.i0down + 1 + dr;
        int best = 0;
        for (int n = 1; n < 5; n++) {
            if (labs((long)(kSW[n] - wantW)) + 2 * labs((long)(kSH[n] - wantH)) < labs((long)(kSW[best] - wantW)) + 2 * labs((long)(kSH[best] - wantH))) best = n;
        }
        [self applySize:best to:w];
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
        if (pg.plusButton == b) { MWShowEditMenu(pg); return; }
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

- (void)homeSize:(UIButton *)b {
    gAddSize = b.tag;
    MWPage *pg = gPickerPage;
    if (pg) MWShowPicker(pg);
}

- (void)openGallery {
    MWPage *pg = gPickerPage;
    if (pg) MWShowPicker(pg);
}

// Maintenir un widget dans la page : la page se ferme, le widget suit le doigt, on le depose ou on veut.
- (void)rowHold:(UILongPressGestureRecognizer *)g {
    static MWWidgetView *nw = nil;
    MWPage *pg = gPickerPage;
    UIView *lv = pg.host;
    if (!pg || !lv) return;
    if (g.state == UIGestureRecognizerStateBegan) {
        NSUInteger before = pg.widgets.count;
        MWAddType(pg, g.view.accessibilityIdentifier);
        if (pg.widgets.count == before) { nw = nil; return; }
        nw = pg.widgets.lastObject;
        gDragging = YES;
        MWScrollLock(YES, lv);
        [lv bringSubviewToFront:nw];
        [UIView animateWithDuration:0.2 animations:^{ gPicker.alpha = 0.02; }];
        nw.center = [g locationInView:lv];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        if (nw) nw.center = [g locationInView:lv];
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) {
        MWWidgetView *w = nw;
        nw = nil;
        if (w) {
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
            MWScrollLock(NO, lv);
            gDragging = NO;
            [lv bringSubviewToFront:w];
            [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ MWLayout(pg); } completion:nil];
            MWRelayoutIcons(pg);
        }
        MWDismissPicker();
    }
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
        if (w.lockMode) ((void (*)(id, SEL))objc_msgSend)(gLock, NSSelectorFromString(@"save"));
        else MWSaveAll();
    }
}

- (void)dismissGallery { MWDismissGallery(); }

- (void)dismissPicker { MWDismissPicker(); }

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
        if ([w.type isEqualToString:@"horlogeana"] || (n % 2 == 0 && [w.type isEqualToString:@"horloge"]) || (n % 4 == 0 && [w.type hasPrefix:@"app:"])) [w refresh];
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
}

// Les widgets restent toujours au-dessus des icones (jamais derriere une app), quelle que soit la circonstance.
static void MWRaiseWidgets(MWPage *pg, UIView *lv) {
    if (gDragging || !lv) return;
    NSArray *sv = lv.subviews;
    for (MWWidgetView *w in pg.widgets) {
        if (w.superview != lv) { [lv addSubview:w]; continue; }
        NSUInteger i = [sv indexOfObject:w];
        BOOL needs = NO;
        for (NSUInteger j = i + 1; j < sv.count; j++) {
            UIView *o = sv[j];
            if (![o isKindOfClass:[MWWidgetView class]] && o != pg.plusButton) { needs = YES; break; }
        }
        if (needs) [lv bringSubviewToFront:w];
    }
}

// les widgets deja enregistres dans une ancienne taille passent en 2x2, 3x2 ou 3x3
static void MWSnap(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv) return;
    MWOrient(pg);
    for (MWWidgetView *w in pg.widgets) {
        NSInteger nw = w.left + w.right + 1, nh = w.up + w.down + 1;
        if ((nw == 1 && nh == 1) || (nw == 2 && nh <= 2) || (nw == 4 && (nh == 2 || nh == 3))) continue;
        NSInteger c0 = w.col - w.left, r0 = w.row - w.up, bc = -1, br = -1, best = NSIntegerMax;
        for (NSInteger r = 0; r + 1 < MWMaxRows(lv); r++) {
            for (NSInteger c = 0; c + 1 < MWCols(lv); c++) {
                NSInteger d = labs((long)(r - r0)) * 5 + labs((long)(c - c0));
                if (d < best && MWRectFree(pg, w, c, r, c + 1, r + 1)) { best = d; bc = c; br = r; }
            }
        }
        if (bc < 0) continue;   // page pleine : on le laisse tel quel
        w.col = bc; w.row = br; w.left = 0; w.up = 0; w.right = 1; w.down = 1;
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
    MWSnap(pg);
    MWLayout(pg);
    MWRelayoutIcons(pg);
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
        if (MWPageIndex(lv) == 0) MWHomeInstall(lv);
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
                    w.grid = d[@"grid"] ? [d[@"grid"] integerValue] : 4;   // anciennes sauvegardes : portrait
                    w.pos = [NSMutableDictionary dictionaryWithDictionary:d[@"pos"] ?: @{}];
                    [w setEditing:gEditing];
                    [pg.widgets addObject:w];
                }
            }
            BOOL fresh = (pg.host == nil);
            MWBind(pg, lv);
            if (fresh) { for (MWWidgetView *w in pg.widgets) [w prime]; }
            MWLog([NSString stringWithFormat:@"page %ld accrochee (%@, x=%.0f, largeur=%.0f, hauteur=%.0f, %lu widget(s))", (long)idx, NSStringFromClass([lv class]), lv.frame.origin.x, lv.bounds.size.width, lv.bounds.size.height, (unsigned long)pg.widgets.count]);
            return;
        }
        if (!gDragging) MWLayout(pg);
        MWRaiseWidgets(pg, lv);
        MWSyncEditing();
        if (gEditing && pg.plusButton && lv.subviews.lastObject != pg.plusButton) [lv bringSubviewToFront:pg.plusButton];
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
            if (moved || gBurst > 0) { MWRelayoutIcons(pg); MWLayout(pg); }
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
%end

%group MWPushHook
%hook SBIconListView
- (CGPoint)originForIconAtIndex:(NSUInteger)index {
    if (gBypass || !gPages) return %orig;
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

// ---------- ecran verrouille : page de widgets (glisser vers la gauche pour l'ouvrir) ----------
@interface SBLockScreenView : UIView
- (void)scrollToPage:(NSInteger)page animated:(BOOL)animated;
@end

@interface MWLockCtl : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, weak) UIScrollView *pageScroll;   // pages d'iOS (code | horloge)
@property (nonatomic, strong) UIView *dots;
@property (nonatomic, assign) BOOL open;
@property (nonatomic, assign) BOOL editMode;
@property (nonatomic, strong) UIButton *addBtn;
@property (nonatomic, strong) UIButton *okBtn;
@property (nonatomic, assign) BOOL home;                  // page affichee sur l'ecran d'accueil
@property (nonatomic, weak) UIScrollView *homeScroll;
@property (nonatomic, weak) UIView *homeList;             // 1re page d'icones
@property (nonatomic, assign) NSInteger addSize;
@property (nonatomic, strong) UIScrollView *list;
@property (nonatomic, strong) UIView *head;      // recherche + apps
@property (nonatomic, strong) UIView *results;
@property (nonatomic, strong) UITextField *field;
- (void)addType:(NSString *)t size:(NSInteger)z;
- (void)place:(UIView *)lv;
@end

// ---------- ouvrir une app apres le code ----------
static NSString *gPending = nil;
static int gPendingTries = 0;

static BOOL MWLocked(void) {
    Class c = NSClassFromString(@"SBLockScreenManager");
    if (!c) return NO;
    id m = ((id (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"sharedInstance"));
    return [[m valueForKey:@"isUILocked"] boolValue];
}

// un code est-il demande ? dans le doute : oui (le code n'est jamais contourne)
static BOOL MWHasCode(void) {
    Class c = NSClassFromString(@"SBDeviceLockController");
    SEL s = NSSelectorFromString(@"isPasscodeLocked");
    if (!c) return YES;
    id d = ((id (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"sharedController"));
    if (![d respondsToSelector:s]) return YES;
    return ((BOOL (*)(id, SEL))objc_msgSend)(d, s);
}

// deverrouillage sans animation : tout est joue 100 fois plus vite pendant la transition
static void MWFastUnlock(void) {
    NSArray *wins = [[UIApplication sharedApplication].windows copy];
    for (UIWindow *w in wins) w.layer.speed = 100.0f;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (UIWindow *w in wins) w.layer.speed = 1.0f;
    });
}

// appareil photo dessine en blanc
static UIImage *MWCameraIcon(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(30, 24), NO, 0.0);
    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 4, 30, 20) cornerRadius:4];
    [p appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(8, 0, 14, 7) cornerRadius:2]];
    [[UIColor whiteColor] setFill];
    [p fill];
    UIBezierPath *lens = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(9, 8, 12, 12)];
    CGContextSetBlendMode(UIGraphicsGetCurrentContext(), kCGBlendModeClear);
    [lens fill];
    CGContextSetBlendMode(UIGraphicsGetCurrentContext(), kCGBlendModeNormal);
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(12, 11, 6, 6)] fill];
    UIImage *im = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return im;
}

// comme iOS 10 : direct a l'ecran d'accueil (ou a la page du code s'il y en a un)
static void MWGoHome(UIView *lv) {
    // « un code est-il defini ? » ; dans le doute on garde la reponse prudente
    BOOL code = MWHasCode();
    Class mc = NSClassFromString(@"MCProfileConnection");
    SEL shared = NSSelectorFromString(@"sharedConnection"), isSet = NSSelectorFromString(@"isPasscodeSet");
    if (mc && [mc respondsToSelector:shared]) {
        id con = ((id (*)(id, SEL))objc_msgSend)(mc, shared);
        if ([con respondsToSelector:isSet]) code = ((BOOL (*)(id, SEL))objc_msgSend)(con, isSet);
    }
    MWFastUnlock();
    if (!code) {
        Class c = NSClassFromString(@"SBLockScreenManager");
        id m = ((id (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"sharedInstance"));
        SEL s = NSSelectorFromString(@"unlockUIFromSource:withOptions:");
        if ([m respondsToSelector:s]) ((void (*)(id, SEL, int, id))objc_msgSend)(m, s, 0, nil);
    }
    // jamais de glissement anime : le defilement n'est pas accelerable
    if (![lv respondsToSelector:@selector(scrollToPage:animated:)]) return;
    if (code) { [(SBLockScreenView *)lv scrollToPage:0 animated:NO]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // secours si l'iPad est reste verrouille : on ne reste jamais bloque
        if (MWLocked() && lv.window) [(SBLockScreenView *)lv scrollToPage:0 animated:YES];
    });
}

static void MWPendingStep(void) {
    if (!gPending) return;
    if (!MWLocked()) { MWLaunchApp(gPending); gPending = nil; return; }
    if (++gPendingTries > 60) { gPending = nil; return; }   // 30 s sans code : on abandonne
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MWPendingStep(); });
}

static void MWOpenAfterCode(NSString *bid) {
    BOOL running = (gPending != nil);
    gPending = [bid copy];
    gPendingTries = 0;
    UIView *lv = gLock.panel.superview;
    [gLock.field resignFirstResponder];
    if (gLock.open && lv) { gLock.open = NO; [gLock place:lv]; }   // laisser voir le code
    // seul le bouton central deverrouille : l'app s'ouvrira apres l'appui
    if (!running) MWPendingStep();
}

// toutes les apps installees (sinon la liste connue)
static NSArray *MWSearchIDs(void) {
    NSMutableArray *ids = [NSMutableArray array];
    @try {
        // seulement les apps qui ont une icone sur l'ecran d'accueil (pas les services caches d'iOS)
        id icons = [NSClassFromString(@"SBIconController") valueForKey:@"sharedInstance"];
        id vis = [[icons valueForKey:@"model"] valueForKey:@"visibleIconIdentifiers"];
        NSSet *shown = [vis isKindOfClass:[NSSet class]] ? vis : [NSSet setWithArray:([vis isKindOfClass:[NSArray class]] ? vis : @[])];
        Class c = NSClassFromString(@"SBApplicationController");
        id ctl = ((id (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"sharedInstance"));
        for (id app in (NSArray *)[ctl valueForKey:@"allApplications"]) {
            NSString *b = [app valueForKey:@"bundleIdentifier"];
            if (b && [shown containsObject:b] && MWAppIcon(b)) [ids addObject:b];
        }
    } @catch (...) {}
    if (!ids.count) for (NSString *b in MWAppIDs()) { if (MWSBApp(b)) [ids addObject:b]; }
    return ids;
}

// fond d'ecran de l'iPad derriere la page widgets
// le dock de l'accueil (celui de Harbor) : il reste au-dessus de la page widgets
static UIView *MWFindDock(UIView *host) {
    for (UIView *o in host.subviews) {
        if ([NSStringFromClass([o class]) rangeOfString:@"Dock"].length) return o;
    }
    return nil;
}

// les points de pages de l'accueil sont caches sur la page widgets
static void MWDock(UIView *host, CGFloat alpha) {
    for (UIView *o in host.subviews) {
        NSString *c = NSStringFromClass([o class]);
        if ([c rangeOfString:@"PageControl"].length) o.alpha = alpha;   // le dock (Harbor) n'est jamais masque
    }
}

@implementation MWLockCtl
- (BOOL)firstPageShown {
    UIView *l = self.homeList, *h = self.homeScroll.superview;
    if (!l.window || !h) return NO;
    return fabs([l convertRect:l.bounds toView:h].origin.x) < 20.0;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    return ![t.view isKindOfClass:[UIControl class]];   // les boutons de musique gardent leur toucher
}

- (void)save {
    NSMutableArray *a = [NSMutableArray array];
    for (MWWidgetView *w in gLockWidgets) [a addObject:@{@"type": w.type, @"size": @(w.lockSize), @"photo": w.photoPath ?: @""}];
    [[NSFileManager defaultManager] createDirectoryAtPath:kMWDir withIntermediateDirectories:YES attributes:nil error:nil];
    [a writeToFile:[kMWDir stringByAppendingPathComponent:@"lockw2.plist"] atomically:YES];
}

- (void)redo {
    UIView *lv = self.panel.superview;
    if (lv) [UIView animateWithDuration:0.3 animations:^{ [self place:lv]; [self.panel layoutIfNeeded]; }];
}

- (void)edit:(BOOL)e {
    self.editMode = e;
    self.addBtn.hidden = !e;
    self.okBtn.hidden = !e;
    if (!e) { [self.list removeFromSuperview]; self.list = nil; }
    for (MWWidgetView *w in gLockWidgets) w.delButton.hidden = !e;
}

- (void)hold:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) [self edit:YES];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (![g isKindOfClass:[UIPanGestureRecognizer class]]) return YES;
    if (g.view == self.homeScroll) {   // accueil : page widgets a gauche de la 1re page
        CGPoint hv = [(UIPanGestureRecognizer *)g velocityInView:g.view];
        return hv.x > fabs(hv.y) && !gEditing && !MWLocked() && [self firstPageShown];
    }
    if ([g.view isKindOfClass:[MWWidgetView class]]) return self.editMode;
    CGPoint v = [(UIPanGestureRecognizer *)g velocityInView:g.view];
    if (fabs(v.x) <= fabs(v.y) || self.editMode || self.list) return NO;
    if (g.view == self.panel) return self.open && v.x < 0;
    // ecran verrouille : vers la droite = widgets, vers la gauche = camera
    CGFloat px = self.pageScroll.contentOffset.x, W = g.view.bounds.size.width;
    return !self.open && (!self.pageScroll || px > W * 0.5);
}

// balayage des pages : prioritaire sur les listes d'Apple (notifications...)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)o {
    return [g isKindOfClass:[UIPanGestureRecognizer class]] && ![g.view isKindOfClass:[MWWidgetView class]]
        && g.view != self.homeScroll && [o isKindOfClass:[UIPanGestureRecognizer class]] && o.delegate != self;
}

- (void)drag:(UIPanGestureRecognizer *)g {
    MWWidgetView *w = (MWWidgetView *)g.view;
    if (g.state == UIGestureRecognizerStateBegan) {
        gLockDrag = YES;
        w.dragStart = w.center;
        [self.scroll bringSubviewToFront:w];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:self.scroll];
        w.center = CGPointMake(w.dragStart.x + t.x, w.dragStart.y + t.y);
    } else {
        gLockDrag = NO;
        CGPoint p = [g locationInView:self.scroll];
        NSUInteger to = NSNotFound;
        for (NSUInteger i = 0; i < gLockWidgets.count; i++) {
            MWWidgetView *o = gLockWidgets[i];
            if (o != w && CGRectContainsPoint(o.frame, p)) { to = i; break; }
        }
        if (to != NSNotFound && g.state == UIGestureRecognizerStateEnded) {
            [gLockWidgets removeObject:w];
            [gLockWidgets insertObject:w atIndex:MIN(to, gLockWidgets.count)];
            [self save];
        }
        [self redo];
    }
}

// toucher un widget : forme suivante (en edition : on quitte l'edition)
- (void)sizeTap:(UITapGestureRecognizer *)g {
    MWWidgetView *w = (MWWidgetView *)g.view;
    if (!self.editMode) {   // choisir la photo : seulement deverrouille, la phototheque reste privee
        if ([w.type isEqualToString:@"photo"] && !MWLocked()) MWShowGallery(w);
        return;
    }
    w.lockSize = (w.lockSize + 1) % 5;
    [self save];
    [self redo];
}

- (void)bgTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:self.scroll];
    for (MWWidgetView *w in gLockWidgets) { if (CGRectContainsPoint(w.frame, p)) return; }
    [self edit:NO];
}

- (void)remove:(UIButton *)b {
    MWWidgetView *w = (MWWidgetView *)b.superview;
    [w.lockName removeFromSuperview];
    [w removeFromSuperview];
    [gLockWidgets removeObject:w];
    [self save];
    [self redo];
}

- (void)addType:(NSString *)t size:(NSInteger)z {
    MWWidgetView *w = [[MWWidgetView alloc] initWithType:t col:0 row:0 up:0 down:0 left:0 right:0];
    for (UIGestureRecognizer *g in [w.gestureRecognizers copy]) [w removeGestureRecognizer:g];
    w.lockMode = YES;
    w.lockSize = MAX(0, MIN(4, z));
    if ([t isEqualToString:@"batterie"]) [w setGradFrom:[UIColor colorWithWhite:0.12 alpha:0.8] to:[UIColor colorWithWhite:0.1 alpha:0.8]];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)];
    UITapGestureRecognizer *tp = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(sizeTap:)];
    lp.delegate = self;
    tp.delegate = self;
    [tp requireGestureRecognizerToFail:lp];
    [w addGestureRecognizer:lp];
    [w addGestureRecognizer:tp];
    UIPanGestureRecognizer *pn = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    pn.delegate = self;
    [w addGestureRecognizer:pn];
    [self.scroll.panGestureRecognizer requireGestureRecognizerToFail:pn];
    [w.delButton removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside];
    [w.delButton addTarget:self action:@selector(remove:) forControlEvents:UIControlEventTouchUpInside];
    w.delButton.hidden = !self.editMode;
    w.lockName = [[UILabel alloc] init];
    w.lockName.text = [MWTypeTitle(t) componentsSeparatedByString:@"  "].lastObject;
    w.lockName.textColor = [UIColor whiteColor];
    w.lockName.font = [UIFont systemFontOfSize:15];
    w.lockName.textAlignment = NSTextAlignmentCenter;
    [self.scroll addSubview:w];
    [self.scroll addSubview:w.lockName];
    [gLockWidgets addObject:w];
    [w prime];
}

// « + » : liste des widgets du tweak pas encore affiches (5 maximum)
- (void)showList {
    if (self.list) { [self.list removeFromSuperview]; self.list = nil; return; }
    CGFloat W = self.panel.bounds.size.width, H = self.panel.bounds.size.height;
    CGFloat lw = MIN(568.0, W - 40.0);
    self.list = [[UIScrollView alloc] initWithFrame:CGRectMake((W - lw) / 2.0, 80, lw, H - 170)];
    self.list.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.97];
    self.list.layer.cornerRadius = 20.0;
    NSArray *zn = @[@"1×1", @"2×1", @"2×2", @"4×2", @"4×3"];
    for (NSInteger i = 0; i < 5; i++) {
        UIButton *zb = [UIButton buttonWithType:UIButtonTypeCustom];
        zb.frame = CGRectMake(11 + i * (lw - 22) / 5.0, 10, (lw - 22) / 5.0 - 6, 38);
        zb.layer.cornerRadius = 19.0;
        zb.tag = i;
        zb.backgroundColor = i == self.addSize ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.18];
        [zb setTitleColor:i == self.addSize ? [UIColor blackColor] : [UIColor whiteColor] forState:UIControlStateNormal];
        [zb setTitle:zn[i] forState:UIControlStateNormal];
        [zb addTarget:self action:@selector(sizePick:) forControlEvents:UIControlEventTouchUpInside];
        [self.list addSubview:zb];
    }
    CGFloat y = 60.0;
    if (gLockWidgets.count >= kMWLockMax) {
        UILabel *m = [[UILabel alloc] initWithFrame:CGRectMake(16, 60, lw - 32, 80)];
        m.numberOfLines = 0;
        m.textColor = [UIColor whiteColor];
        m.textAlignment = NSTextAlignmentCenter;
        m.text = MWL(@"5 widgets au maximum. Enlève-en un avec « − » pour en choisir un autre.");
        [self.list addSubview:m];
        y = 150.0;
    } else {
        NSArray *groups = @[@[@"Applications", @[@"apps"]],
                            @[@"Heure et date", @[@"horloge", @"horlogeana", @"date", @"mois", @"decompte"]],
                            @[@"Météo et ciel", @[@"meteo", @"previsions", @"lune"]],
                            @[@"Organisation", @[@"calendrier", @"rappels", @"notes"]],
                            @[@"Médias", @[@"musique", @"photo", @"actus"]],
                            @[@"Appareil", @[@"batterie", @"stockage", @"memoire"]]];
        NSMutableSet *used = [NSMutableSet set];
        for (MWWidgetView *w in gLockWidgets) [used addObject:w.type];
        for (NSArray *gr in groups) {
            BOOL headed = NO;
            for (NSString *t in gr[1]) {
                if ([used containsObject:t]) continue;
                if (!headed) {
                    headed = YES;
                    UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(20, y, lw - 40, 30)];
                    h.text = MWL(gr[0]);
                    h.textColor = [UIColor whiteColor];
                    h.font = [UIFont boldSystemFontOfSize:19];
                    [self.list addSubview:h];
                    y += 34.0;
                }
                UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
                b.frame = CGRectMake(11, y, lw - 22, 46);
                b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
                b.layer.cornerRadius = 12.0;
                [b setTitle:MWTypeTitle(t) forState:UIControlStateNormal];
                b.accessibilityIdentifier = t;
                [b addTarget:self action:@selector(pick:) forControlEvents:UIControlEventTouchUpInside];
                [self.list addSubview:b];
                y += 56.0;
            }
        }
    }
    self.list.contentSize = CGSizeMake(lw, y + 4.0);
    [self.panel addSubview:self.list];
}

- (void)okTap { [self edit:NO]; }
- (void)sizePick:(UIButton *)b {
    self.addSize = b.tag;
    [self.list removeFromSuperview];
    self.list = nil;
    [self showList];
}

- (void)pick:(UIButton *)b {
    NSString *t = b.accessibilityIdentifier;
    [self.list removeFromSuperview];
    self.list = nil;
    [self addType:t size:self.addSize];
    [self save];
    [self redo];
}

// barre de recherche ; champ vide = apps frequentes
- (void)fillApps {
    for (UIView *v in [self.results.subviews copy]) [v removeFromSuperview];
    NSString *q = self.field.text;
    NSMutableArray *ids = [NSMutableArray array];
    self.results.hidden = !q.length;
    if (q.length) {
        for (NSString *b in MWSearchIDs()) {
            if (ids.count < 8 && [MWAppName(b) rangeOfString:q options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) [ids addObject:b];
        }
    }
    CGFloat cell = self.results.bounds.size.width / 4.0;
    for (NSUInteger i = 0; i < ids.count; i++) {
        CGFloat x = (i % 4) * cell, y = (i / 4) * 108.0;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(x + (cell - 72.0) / 2.0, y + 8.0, 72.0, 72.0);
        [b setImage:MWAppIcon(ids[i]) forState:UIControlStateNormal];
        b.imageView.contentMode = UIViewContentModeScaleAspectFit;
        b.accessibilityIdentifier = ids[i];
        [b addTarget:self action:@selector(openApp:) forControlEvents:UIControlEventTouchUpInside];
        [self.results addSubview:b];
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(x, y + 82.0, cell, 20.0)];
        l.text = MWAppName(ids[i]);
        l.textColor = [UIColor whiteColor];
        l.font = [UIFont systemFontOfSize:14];
        l.textAlignment = NSTextAlignmentCenter;
        [self.results addSubview:l];
    }
}

- (CGFloat)placeHead:(CGFloat)x width:(CGFloat)total {
    if (!self.head) {
        self.head = [[UIView alloc] init];
        self.field = [[UITextField alloc] init];
        self.field.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
        self.field.layer.cornerRadius = 18.0;
        self.field.textColor = [UIColor whiteColor];
        self.field.font = [UIFont systemFontOfSize:20];
        self.field.placeholder = MWL(@"Rechercher");
        self.field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 18, 1)];
        self.field.leftViewMode = UITextFieldViewModeAlways;
        self.field.clearButtonMode = UITextFieldViewModeAlways;
        self.field.autocorrectionType = UITextAutocorrectionTypeNo;
        self.field.returnKeyType = UIReturnKeyDone;
        [self.field addTarget:self action:@selector(typed) forControlEvents:UIControlEventEditingChanged];
        [self.field addTarget:self action:@selector(done) forControlEvents:UIControlEventEditingDidEndOnExit];
        self.results = [[UIView alloc] init];
        [self.head addSubview:self.field];
        [self.head addSubview:self.results];
        [self.scroll addSubview:self.head];
    }
    CGFloat hh = self.field.text.length ? 280.0 : 48.0;
    self.head.frame = CGRectMake(x, 8.0, total, hh);
    self.field.frame = CGRectMake(0, 0, total, 48.0);
    self.results.frame = CGRectMake(0, 56.0, total, 216.0);
    [self fillApps];
    return 8.0 + hh + 20.0;
}

- (void)done { [self.field resignFirstResponder]; }
- (void)typed { [self redo]; }
- (void)openApp:(UIButton *)b { MWOpenAfterCode(b.accessibilityIdentifier); }

// les 3 boutons : camera, verrouillage, widgets
- (void)pageTap:(UIButton *)b {
    if (b.tag == 0) { MWOpenAfterCode(@"com.apple.camera"); return; }
    UIView *lv = self.panel.superview;
    if (!lv) return;
    [self edit:NO];
    [self done];
    self.open = (b.tag == 2);
    if (self.open) for (MWWidgetView *w in gLockWidgets) [w prime];
    [lv bringSubviewToFront:self.panel];
    [lv bringSubviewToFront:self.dots];
    [UIView animateWithDuration:0.3 animations:^{ [self place:lv]; }];
}

- (void)place:(UIView *)lv {
    if (gLockDrag || gPageDrag) return;
    CGFloat W = lv.bounds.size.width, H = lv.bounds.size.height;
    self.panel.frame = CGRectMake(self.open ? 0 : -W, 0, W, H);
    self.pageScroll.transform = CGAffineTransformMakeTranslation(self.open ? W : 0, 0);   // l'horloge part avec la page
    CGFloat foot = H;
    UIView *dock = self.home ? MWFindDock(lv) : nil;   // les widgets s'arretent au-dessus du dock
    if (dock && CGRectGetMinY(dock.frame) > H / 2.0) foot = CGRectGetMinY(dock.frame);
    self.scroll.frame = CGRectMake(0, 64, W, foot - 64);
    CGFloat gap = 14.0, unit = MIN(170.0, (W - 40.0 - 3.0 * gap) / 4.0);
    CGFloat total = 4.0 * unit + 3.0 * gap, x = (W - total) / 2.0;
    CGFloat y = [self placeHead:x width:MIN(total, 700.0)];
    self.head.center = CGPointMake(W / 2.0, self.head.center.y);
    BOOL occ[24][4] = {{NO}};
    CGFloat bottom = y;
    for (MWWidgetView *w in gLockWidgets) {
        NSInteger z = MAX(0, MIN(4, w.lockSize)), sw = kSW[z], sh = kSH[z];
        BOOL done = NO;
        for (NSInteger r = 0; r + sh <= 24 && !done; r++) {
            for (NSInteger c = 0; c + sw <= 4 && !done; c++) {
                BOOL ok = YES;
                for (NSInteger j = r; j < r + sh; j++)
                    for (NSInteger i = c; i < c + sw; i++) if (occ[j][i]) ok = NO;
                if (!ok) continue;
                for (NSInteger j = r; j < r + sh; j++)
                    for (NSInteger i = c; i < c + sw; i++) occ[j][i] = YES;
                done = YES;
                CGFloat ww = sw * unit + (sw - 1) * gap, hh;
                CGFloat wx = x + c * (unit + gap), wy = y + r * (unit + gap + 16.0);
                hh = sh * unit + (sh - 1) * (gap + 16.0);
                w.bounds = CGRectMake(0, 0, ww, hh);
                w.center = CGPointMake(wx + ww / 2.0, wy + hh / 2.0);
                [w setNeedsLayout];
                w.lockName.frame = CGRectMake(wx, wy + hh + 2.0, ww, 20.0);
                bottom = MAX(bottom, wy + hh + 24.0);
            }
        }
    }
    self.scroll.contentSize = CGSizeMake(W, bottom + 70.0);   // le dernier passe au-dessus des points
    if (self.home) MWDock(lv, self.open ? 0.0 : 1.0);
    // les boules : rondes, sans cadre
    self.dots.frame = CGRectMake((W - 156.0) / 2.0, H - 56.0, 156.0, 44.0);
    NSArray *d = self.dots.subviews;
    for (NSUInteger i = 0; i < d.count; i++) ((UIView *)d[i]).alpha = (i == (self.open ? 2 : 1)) ? 1.0 : 0.4;
}

// les pages suivent le doigt : vers la gauche = widgets, vers la droite = retour
- (void)pagePan:(UIPanGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan && g.view == self.homeScroll) {
        UIView *host = self.homeScroll.superview;
        if (!host) return;
        self.home = YES;
        self.open = NO;
        [self edit:NO];
        UIView *dock = MWFindDock(host);
        if (dock) [host insertSubview:self.panel belowSubview:dock];
        else [host addSubview:self.panel];
        self.pageScroll = self.homeScroll;
    }
    UIView *lv = self.panel.superview;
    if (!lv) return;
    CGFloat W = lv.bounds.size.width, t = [g translationInView:lv].x, v = [g velocityInView:lv].x;
    if (g.state == UIGestureRecognizerStateBegan) {
        [self done];
        gPageDrag = NO;
        if (!self.open) { for (MWWidgetView *w in gLockWidgets) [w prime]; }
        if (!self.home) [lv bringSubviewToFront:self.panel];
        [lv bringSubviewToFront:self.dots];
        [self place:lv];
        gPageDrag = YES;
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGFloat x = MAX(-W, MIN(0.0, (self.open ? 0.0 : -W) + t));
        self.panel.frame = CGRectMake(x, 0, W, lv.bounds.size.height);
        self.pageScroll.transform = CGAffineTransformMakeTranslation(x + W, 0);
    } else {
        gPageDrag = NO;
        if (g.state == UIGestureRecognizerStateEnded) {
            if (!self.open && (t > W * 0.22 || v > 500.0)) self.open = YES;
            else if (!self.home && !self.open && (t < -W * 0.22 || v < -500.0)) MWOpenAfterCode(@"com.apple.camera");
            else if (self.open && (t < -W * 0.22 || v < -500.0)) self.open = NO;
        }
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{ [self place:lv]; } completion:^(BOOL f) {
            if (self.home && !self.open) [self.panel removeFromSuperview];
        }];
    }
}

- (UIPanGestureRecognizer *)pagePanOn:(UIView *)v {
    UIPanGestureRecognizer *g = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pagePan:)];
    g.maximumNumberOfTouches = 1;
    g.delegate = self;
    [v addGestureRecognizer:g];
    return g;
}
@end


static void MWLockAttach(UIView *lv) {
    @try {
        if (lv.bounds.size.width < 50.0) return;
        if (gLock.home && !MWLocked()) return;   // la page est sur l'accueil
        if (!gPages) MWBoot();
        if (!gLock) {
            gLock = [[MWLockCtl alloc] init];
            gLock.panel = [[UIView alloc] initWithFrame:lv.bounds];
            gLock.panel.backgroundColor = [UIColor clearColor];
            gLock.scroll = [[UIScrollView alloc] initWithFrame:lv.bounds];
            [gLock.panel addSubview:gLock.scroll];
            gLockWidgets = [NSMutableArray array];
            NSArray *saved = [NSArray arrayWithContentsOfFile:[kMWDir stringByAppendingPathComponent:@"lockw2.plist"]];
            if (!saved) saved = @[@{@"type": @"meteo", @"size": @2}, @{@"type": @"decompte", @"size": @2}, @{@"type": @"batterie", @"size": @2}];
            for (NSDictionary *d in saved) {
                [gLock addType:d[@"type"] size:[d[@"size"] integerValue]];
                MWWidgetView *w = gLockWidgets.lastObject;
                if ([d[@"photo"] length]) { w.photoPath = d[@"photo"]; [w applyPhoto]; }
            }
            gLock.addBtn = [UIButton buttonWithType:UIButtonTypeCustom];
            gLock.addBtn.frame = CGRectMake(16, 24, 44, 34);
            gLock.addBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
            gLock.addBtn.layer.cornerRadius = 17.0;
            [gLock.addBtn setTitle:@"+" forState:UIControlStateNormal];
            gLock.addBtn.titleLabel.font = [UIFont systemFontOfSize:26];
            [gLock.addBtn addTarget:gLock action:@selector(showList) forControlEvents:UIControlEventTouchUpInside];
            gLock.addBtn.hidden = YES;
            [gLock.panel addSubview:gLock.addBtn];
            gLock.okBtn = [UIButton buttonWithType:UIButtonTypeCustom];
            gLock.okBtn.frame = CGRectMake(lv.bounds.size.width - 70, 24, 54, 34);
            gLock.okBtn.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
            gLock.okBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
            gLock.okBtn.layer.cornerRadius = 17.0;
            [gLock.okBtn setTitle:@"OK" forState:UIControlStateNormal];
            [gLock.okBtn addTarget:gLock action:@selector(okTap) forControlEvents:UIControlEventTouchUpInside];
            gLock.okBtn.hidden = YES;
            [gLock.panel addSubview:gLock.okBtn];
            gLock.addSize = 2;
            UITapGestureRecognizer *bg = [[UITapGestureRecognizer alloc] initWithTarget:gLock action:@selector(bgTap:)];
            bg.delegate = gLock;
            bg.cancelsTouchesInView = NO;
            [gLock.scroll addGestureRecognizer:bg];
            [gLock.scroll.panGestureRecognizer requireGestureRecognizerToFail:[gLock pagePanOn:gLock.panel]];
            gLock.dots = [[UIView alloc] init];
            for (int i = 0; i < 3; i++) {
                UIButton *bt = [UIButton buttonWithType:UIButtonTypeCustom];
                bt.frame = CGRectMake((2 - i) * 56.0, 0, 44, 44);
                bt.tag = i;
                if (i == 0) {
                    [bt setImage:MWCameraIcon() forState:UIControlStateNormal];
                } else {
                    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(16, 16, 12, 12)];
                    dot.backgroundColor = [UIColor whiteColor];
                    dot.layer.cornerRadius = 6.0;
                    dot.userInteractionEnabled = NO;
                    [bt addSubview:dot];
                }
                [bt addTarget:gLock action:@selector(pageTap:) forControlEvents:UIControlEventTouchUpInside];
                [gLock.dots addSubview:bt];
            }
        }
        if (gLock.panel.superview != lv) {   // nouvel ecran verrouille : on repart ferme
            if (gLock.home) MWDock(gLock.homeScroll.superview, 1.0);
            gLock.open = NO;
            gLock.home = NO;
            [gLock edit:NO];
            [lv addSubview:gLock.panel];
            [lv addSubview:gLock.dots];
            gLock.pageScroll.transform = CGAffineTransformIdentity;
            gLock.pageScroll = nil;
            for (UIView *sv in lv.subviews) {
                if (sv != gLock.panel && [sv isKindOfClass:[UIScrollView class]]) { gLock.pageScroll = (UIScrollView *)sv; break; }
            }
            static char kPan;
            if (!objc_getAssociatedObject(lv, &kPan)) {   // un seul geste par ecran
                UIPanGestureRecognizer *pp = [gLock pagePanOn:lv];
                [gLock.pageScroll.panGestureRecognizer requireGestureRecognizerToFail:pp];
                objc_setAssociatedObject(lv, &kPan, pp, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        gLock.pageScroll.scrollEnabled = NO;   // glisser sur l'ecran ne deverrouille jamais
        [gLock place:lv];
    } @catch (NSException *e) {
        MWLog([NSString stringWithFormat:@"exception ecran verrouille: %@", e]);
    }
}


static void MWHomeInstall(UIView *list) {
    if (!gLock) return;
    UIView *v = list.superview;
    while (v && ![v isKindOfClass:[UIScrollView class]]) v = v.superview;
    if (!v) return;
    gLock.homeList = list;
    gLock.homeScroll = (UIScrollView *)v;
    static char kHome;
    if (objc_getAssociatedObject(v, &kHome)) return;
    UIPanGestureRecognizer *p = [gLock pagePanOn:v];
    [((UIScrollView *)v).panGestureRecognizer requireGestureRecognizerToFail:p];
    objc_setAssociatedObject(v, &kHome, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// le texte « > deverrouiller » et son reflet anime sont remplaces par « Press to unlock »
static void MWUnlockText(UIView *glint) {
    UIView *a = glint.superview;
    while (a && ![NSStringFromClass([a class]) isEqualToString:@"SBLockScreenView"]) a = a.superview;
    if (!a) return;   // le curseur « eteindre » garde son texte
    glint.hidden = YES;
    UILabel *l = (UILabel *)[glint.superview viewWithTag:883];
    if (!l) {
        l = [[UILabel alloc] init];
        l.tag = 883;
        l.text = @"Press to unlock";
        l.textColor = [UIColor whiteColor];
        l.font = [UIFont systemFontOfSize:22];
        l.textAlignment = NSTextAlignmentCenter;
        [glint.superview addSubview:l];
    }
    CGRect f = glint.frame;
    l.frame = CGRectMake(CGRectGetMidX(f) - 150.0, CGRectGetMidY(f) - 18.0, 300.0, 36.0);
}

%group MWNoSlideText
%hook _UIGlintyStringView
- (void)layoutSubviews {
    %orig;
    MWUnlockText((UIView *)self);
}
- (void)didMoveToWindow {
    %orig;
    MWUnlockText((UIView *)self);
}
%end
%end

// l'ecran verrouille ne s'eteint plus tout seul : seul le bouton d'alimentation l'eteint
%hook SBBacklightController
- (void)_lockScreenDimTimerFired { }
- (double)defaultLockScreenDimInterval { return 86400.0; }
- (double)defaultLockScreenDimIntervalWhenNotificationsPresent { return 86400.0; }
%end

%hook SBLockScreenView
- (void)layoutSubviews {
    %orig;
    MWLockAttach((UIView *)self);
}
- (void)didMoveToWindow {
    %orig;
    if (((UIView *)self).window) [(UIView *)self setNeedsLayout];
}
%end

// bouton principal sur l'ecran verrouille : « Press to unlock »
%group MWHomeButton
%hook SBUIController
- (BOOL)clickedMenuButton {
    MWLog(@"bouton principal : clickedMenuButton");
    UIView *lv = gLock.panel.superview;
    if (!lv.window || !MWLocked()) return %orig;
    Class c = NSClassFromString(@"SBBacklightController");
    SEL on = NSSelectorFromString(@"screenIsOn");
    if (c) {   // ecran eteint : le bouton ne fait que l'allumer
        id b = ((id (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"sharedInstance"));
        if ([b respondsToSelector:on] && !((BOOL (*)(id, SEL))objc_msgSend)(b, on)) return %orig;
    }
    // deja sur la page du code : comportement normal
    if (gLock.pageScroll && gLock.pageScroll.contentOffset.x < lv.bounds.size.width * 0.5) return %orig;
    if (gLock.open) { gLock.open = NO; [gLock place:lv]; }
    MWGoHome(lv);
    return YES;
}
%end
%end

// animation d'arrivee des icones d'iOS 9 : on la joue sans animation
%group MWNoScatter
%hook SBUIController
- (void)restoreContentAndUnscatterIconsAnimated:(BOOL)animated {
    MWLog(@"icones : restoreContentAndUnscatterIconsAnimated");
    %orig(NO);
}
%end
%end

%group MWNoScatter2
%hook SBIconController
- (void)unscatterAnimated:(BOOL)animated afterDelay:(double)delay withCompletion:(id)completion {
    MWLog(@"icones : unscatterAnimated");
    %orig(NO, 0.0, completion);
}
%end
%end

// supprime l'animation de deverrouillage : les animations sont accelerees pendant la transition
%group MWNoUnlockAnim
%hook SBLockScreenManager
- (BOOL)_finishUIUnlockFromSource:(int)source withOptions:(id)options {
    MWLog(@"animation de deverrouillage : hook appele");
    MWFastUnlock();
    __block BOOL r = NO;
    [UIView performWithoutAnimation:^{ r = %orig; }];
    return r;
}
%end
%end

%ctor {
    %init;
    if (objc_getClass("_UIGlintyStringView")) {
        %init(MWNoSlideText);
    }
    Class um = objc_getClass("SBLockScreenManager");
    if (um && class_getInstanceMethod(um, NSSelectorFromString(@"_finishUIUnlockFromSource:withOptions:"))) {
        %init(MWNoUnlockAnim);
    }
    Class ui = objc_getClass("SBUIController");
    if (ui && class_getInstanceMethod(ui, NSSelectorFromString(@"clickedMenuButton"))) {
        %init(MWHomeButton);
    }
    if (ui && class_getInstanceMethod(ui, NSSelectorFromString(@"restoreContentAndUnscatterIconsAnimated:"))) {
        %init(MWNoScatter);
    }
    Class ic = objc_getClass("SBIconController");
    if (ic && class_getInstanceMethod(ic, NSSelectorFromString(@"unscatterAnimated:afterDelay:withCompletion:"))) {
        %init(MWNoScatter2);
    }
    Class c = objc_getClass("SBIconController");
    if (c && class_getInstanceMethod(c, @selector(setIsEditing:))) {
        %init(MWEditHook);
    }
    Class lc = objc_getClass("SBIconListView");
    if (lc && class_getInstanceMethod(lc, @selector(originForIconAtIndex:))) {
        gPushAPI = YES;
        %init(MWPushHook);
    }
    MWLog([NSString stringWithFormat:@"MeteoWidget 5.4.0 charge (placement des icones: %d)", (int)gPushAPI]);
}
