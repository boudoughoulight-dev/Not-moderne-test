// MeteoWidget 5.0.0 - widgets style iOS 18 pour iOS 9 (SpringBoard, armv7)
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
static UIPageControl *gDots = nil;
static NSString *gSelected = nil;
static CGFloat gListY = 0;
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

static NSArray *MWInfoRows(NSString *t) {
    NSString *db = @"/var/mobile/Library/Calendar/Calendar.sqlitedb";
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale currentLocale];
    df.dateFormat = [t isEqualToString:@"calendrier"] ? @"d MMM · HH:mm" : @"d MMM";
    NSMutableArray *out = [NSMutableArray array];
    NSArray *rows = nil;
    if ([t isEqualToString:@"calendrier"]) {
        double now = [NSDate timeIntervalSinceReferenceDate];
        rows = MWSQL(db, [NSString stringWithFormat:@"SELECT ci.summary, oc.occurrence_start_date FROM OccurrenceCache oc JOIN CalendarItem ci ON ci.ROWID = oc.event_id WHERE oc.occurrence_end_date >= %.0f ORDER BY oc.occurrence_start_date LIMIT 7", now], 2);
        if (!rows) rows = MWSQL(db, [NSString stringWithFormat:@"SELECT summary, start_date FROM CalendarItem WHERE entity_type = 2 AND end_date >= %.0f ORDER BY start_date LIMIT 7", now], 2);
    } else if ([t isEqualToString:@"rappels"]) {
        rows = MWSQL(db, @"SELECT summary FROM CalendarItem WHERE entity_type = 3 AND completion_date IS NULL LIMIT 99", 1);
    } else if ([t isEqualToString:@"notes"]) {
        NSString *n = @"/var/mobile/Library/Notes/notes.sqlite";
        rows = MWSQL(n, @"SELECT ZTITLE, ZMODIFICATIONDATE FROM ZNOTE ORDER BY ZMODIFICATIONDATE DESC LIMIT 7", 2);
    } else {
        NSString *xml = MWHTTP(@"https://www.francetvinfo.fr/titres.rss");
        if (!xml) return nil;
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<item>.*?<title>(.*?)</title>" options:NSRegularExpressionDotMatchesLineSeparators error:nil];
        for (NSTextCheckingResult *m in [re matchesInString:xml options:0 range:NSMakeRange(0, xml.length)]) {
            NSString *ti = [xml substringWithRange:[m rangeAtIndex:1]];
            ti = [ti stringByReplacingOccurrencesOfString:@"<![CDATA[" withString:@""];
            ti = [ti stringByReplacingOccurrencesOfString:@"]]>" withString:@""];
            ti = [ti stringByReplacingOccurrencesOfString:@"&#039;" withString:@"'"];
            ti = [ti stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
            [out addObject:@[ti, @""]];
            if (out.count >= 7) break;
        }
        return out;
    }
    if (!rows) return nil;
    for (NSArray *r in rows) {
        NSString *d = @"";
        if (r.count > 1 && [r[1] isKindOfClass:[NSNumber class]]) d = [df stringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:[r[1] doubleValue]]];
        [out addObject:@[MWStr(r[0]), d]];
    }
    return out;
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
                for (NSUInteger i = 0; i < 6; i++) {
                    NSString *t = MWAt(times, i);
                    NSNumber *a = MWNum(MWAt(mx, i)), *b = MWNum(MWAt(mn, i));
                    if (![t isKindOfClass:[NSString class]] || !a || !b) break;
                    [days addObject:@{@"d": MWShortDay(t), @"c": MWNum(MWAt(codes, i)) ?: @0, @"mx": a, @"mn": b}];
                }
                if (days.count) out[@"days"] = days;
            }
            NSDictionary *hy = root[@"hourly"];
            if ([hy isKindOfClass:[NSDictionary class]]) {
                NSDateFormatter *hf = [[NSDateFormatter alloc] init];
                hf.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
                hf.dateFormat = @"yyyy-MM-dd'T'HH:mm";
                NSString *now = [hf stringFromDate:[NSDate date]];
                NSArray *ht = hy[@"time"];
                NSMutableArray *hours = [NSMutableArray array];
                for (NSUInteger i = 0; i < [ht count] && hours.count < 6; i++) {
                    NSString *x = ht[i];
                    if (![x isKindOfClass:[NSString class]] || x.length < 16 || [x compare:now] != NSOrderedDescending) continue;
                    int h = [[x substringWithRange:NSMakeRange(11, 2)] intValue];
                    NSNumber *tp = MWNum(MWAt(hy[@"temperature_2m"], i));
                    if (!tp) continue;
                    [hours addObject:@[[NSString stringWithFormat:@"%d h", h], MWNum(MWAt(hy[@"weathercode"], i)) ?: @0, [NSString stringWithFormat:@"%d°", MWT([tp doubleValue])], @(h >= 6 && h < 19)]];
                }
                out[@"hours"] = hours;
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

// pochette par defaut : note sur fond rose
static UIImage *MWNoteArt(void) {
    static UIImage *im = nil;
    if (im) return im;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(124, 124), YES, 0);
    [[UIColor colorWithRed:1.0 green:0.78 blue:0.82 alpha:1.0] setFill];
    UIRectFill(CGRectMake(0, 0, 124, 124));
    [@"\u266B" drawInRect:CGRectMake(28, 18, 96, 96) withAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:72], NSForegroundColorAttributeName: [UIColor colorWithRed:0.78 green:0.12 blue:0.27 alpha:1.0]}];
    im = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return im;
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

@interface MWWidgetView : UIView
@property (nonatomic, copy) NSString *type;
@property (nonatomic, weak) MWPage *page;
@property (nonatomic, assign) NSInteger col;
@property (nonatomic, assign) NSInteger gridCols;   // grille de la position actuelle (4 portrait, 5 paysage)
@property (nonatomic, assign) NSInteger pCol;       // position memorisee en portrait (-1 = aucune)
@property (nonatomic, assign) NSInteger pRow;
@property (nonatomic, assign) NSInteger lCol;       // position memorisee en paysage
@property (nonatomic, assign) NSInteger lRow;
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
@property (nonatomic, strong) NSArray *events;
@property (nonatomic, strong) UIImageView *canvas;
@property (nonatomic, strong) UIImageView *photoView;
@property (nonatomic, copy) NSString *photoPath;
@property (nonatomic, strong) NSDictionary *data;
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, copy) NSString *status;
@property (nonatomic, assign) double stamp;
@property (nonatomic, strong) UIButton *prevBtn;
@property (nonatomic, strong) UIButton *playBtn;
@property (nonatomic, strong) UIButton *nextBtn;
@property (nonatomic, strong) CAGradientLayer *grad;
@property (nonatomic, strong) UIButton *delButton;
@property (nonatomic, strong) UIView *handleBR;
- (instancetype)initWithType:(NSString *)type col:(NSInteger)col row:(NSInteger)row up:(NSInteger)up down:(NSInteger)down left:(NSInteger)left right:(NSInteger)right;
- (void)applyInfo:(NSDictionary *)info stale:(BOOL)stale;
- (void)showStatus:(NSString *)s;
- (void)refresh;
- (void)applyPhoto;
- (void)prime;
- (void)setEditing:(BOOL)e;
- (void)redraw;
@end

static void MWFetch(NSUInteger idx, NSString *lastErr);
static BOOL MWIsWeatherType(NSString *t) { return [t isEqualToString:@"meteo"] || [t isEqualToString:@"previsions"]; }

@interface MWManager : NSObject <UIGestureRecognizerDelegate, UIScrollViewDelegate>
- (void)widgetLongPress:(UILongPressGestureRecognizer *)g;
- (void)widgetTap:(UITapGestureRecognizer *)g;
- (void)widgetPan:(UIPanGestureRecognizer *)g;
- (void)handlePan:(UIPanGestureRecognizer *)g;
- (void)deleteTapped:(UIButton *)b;
- (void)plusTapped:(UIButton *)b;
- (void)musicTapped:(UIButton *)b;
- (void)pickTapped:(UIButton *)b;
- (void)selectTapped:(UIButton *)b;
- (void)typeSwitched:(UISwitch *)sw;
- (void)rowHold:(UILongPressGestureRecognizer *)g;
- (void)openGallery;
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

// ---------- dessin : coordonnees des esquisses (S 180x180, M 377x180, L 377x377) ----------
static void MWTx(NSString *s, CGFloat x, CGFloat y, CGFloat w, CGFloat size, CGFloat weight, UIColor *col, NSTextAlignment al) {
    if (!s.length) return;
    NSMutableParagraphStyle *p = [[NSMutableParagraphStyle alloc] init];
    p.alignment = al;
    p.lineBreakMode = NSLineBreakByTruncatingTail;
    [s drawInRect:CGRectMake(x, y, w, size * 1.35) withAttributes:@{NSFontAttributeName: MWSysFont(size, weight), NSForegroundColorAttributeName: col, NSParagraphStyleAttributeName: p}];
}
// lignes « libelle ... valeur » separees par un trait
static void MWRows(NSArray *rows, NSUInteger max, CGFloat x, CGFloat y, CGFloat w, CGFloat h, UIColor *col) {
    for (NSUInteger i = 0; i < rows.count && i < max; i++) {
        CGFloat ry = y + i * h;
        if (i) { [[col colorWithAlphaComponent:0.2] setFill]; UIRectFillUsingBlendMode(CGRectMake(x, ry, w, 1), kCGBlendModeNormal); }
        NSString *b = rows[i][1];
        CGFloat bw = b.length ? MIN(w * 0.6, ceil([b sizeWithAttributes:@{NSFontAttributeName: MWSysFont(14, 0.4)}].width) + 2) : 0;
        MWTx(rows[i][0], x, ry + (h - 19) / 2, w - bw - 6, 14, 0, col, NSTextAlignmentLeft);
        MWTx(b, x + w - bw, ry + (h - 19) / 2, bw, 14, 0.4, col, NSTextAlignmentRight);
    }
}
static UIColor *MWA(CGFloat w, CGFloat a) { return [UIColor colorWithWhite:w alpha:a]; }
static void MWBox(CGRect r, CGFloat rad, UIColor *c) { [c setFill]; [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:rad] fill]; }
static void MWDot(CGFloat x, CGFloat y, CGFloat r, UIColor *c) { MWBox(CGRectMake(x - r, y - r, r * 2, r * 2), r, c); }
static void MWLine(CGPoint a, CGPoint b, CGFloat w, UIColor *c) {
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:a];
    [p addLineToPoint:b];
    p.lineWidth = w;
    p.lineCapStyle = kCGLineCapRound;
    [c setStroke];
    [p stroke];
}
// icone meteo dessinee (soleil, nuage, pluie, lune)
static void MWIcon(int code, BOOL day, CGFloat x, CGFloat y, CGFloat s) {
    BOOL cloud = code > 0;
    if (code <= 2) MWDot(x + (cloud ? s * 0.68 : s * 0.5), y + (cloud ? s * 0.3 : s * 0.5), s * (cloud ? 0.2 : 0.3), day ? MWRGB(1.0, 0.84, 0.04) : MWA(0.95, 1));
    if (!cloud) return;
    UIColor *w = MWA(1, 1);
    MWDot(x + s * 0.3, y + s * 0.6, s * 0.18, w);
    MWDot(x + s * 0.52, y + s * 0.5, s * 0.26, w);
    MWDot(x + s * 0.72, y + s * 0.62, s * 0.17, w);
    MWBox(CGRectMake(x + s * 0.3, y + s * 0.58, s * 0.42, s * 0.21), 0, w);
    if (code >= 51) for (int i = 0; i < 3; i++) MWLine(CGPointMake(x + s * (0.34 + i * 0.18), y + s * 0.84), CGPointMake(x + s * (0.3 + i * 0.18), y + s * 0.98), s * 0.06, MWRGB(0.42, 0.77, 1.0));
}
static void MWRing(CGFloat x, CGFloat y, CGFloat r, double p, UIColor *col, NSString *t) {
    for (int k = 0; k < 2; k++) {
        double v = k ? MIN(1.0, p) : 1.0;
        if (v <= 0) continue;
        UIBezierPath *a = [UIBezierPath bezierPathWithArcCenter:CGPointMake(x, y) radius:r startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI * v clockwise:YES];
        a.lineWidth = r * 0.2;
        a.lineCapStyle = kCGLineCapRound;
        [(k ? col : MWRGB(0.91, 0.91, 0.93)) setStroke];
        [a stroke];
    }
    MWTx(t, x - r, y - r * 0.3, r * 2, r * 0.45, 0.3, MWA(0.07, 1), NSTextAlignmentCenter);
}
static void MWDevice(int kind, CGFloat x, CGFloat y, CGFloat s) {
    UIColor *ink = MWA(0.1, 1);
    CGRect r = kind == 0 ? CGRectMake(-7, -10, 14, 20) : (kind == 2 ? CGRectMake(-6, -6, 12, 12) : (kind == 3 ? CGRectMake(-10, -5, 20, 11) : CGRectZero));
    UIBezierPath *p = kind == 1 ? [UIBezierPath bezierPathWithArcCenter:CGPointMake(x, y) radius:8 * s startAngle:M_PI endAngle:0 clockwise:YES]
        : [UIBezierPath bezierPathWithRoundedRect:CGRectMake(x + r.origin.x * s, y + r.origin.y * s, r.size.width * s, r.size.height * s) cornerRadius:3 * s];
    p.lineWidth = 1.7 * s;
    [ink setStroke];
    [p stroke];
    if (kind == 1) { MWBox(CGRectMake(x - 10 * s, y, 4 * s, 8 * s), 2 * s, ink); MWBox(CGRectMake(x + 6 * s, y, 4 * s, 8 * s), 2 * s, ink); }
}
static void MWClock(CGPoint c, CGFloat r, NSString *zone, BOOL dark, BOOL nums) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    if (zone) cal.timeZone = [NSTimeZone timeZoneWithName:zone];
    NSDateComponents *d = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond) fromDate:[NSDate date]];
    UIColor *ink = dark ? MWA(1, 1) : MWA(0, 1), *orange = MWRGB(1.0, 0.62, 0.04);
    MWDot(c.x, c.y, r, dark ? MWRGB(0.17, 0.17, 0.18) : MWA(1, 1));
    for (int i = 0; i < 60; i++) {
        double a = i * M_PI / 30.0, in = (i % 5) ? 0.88 : 0.83;
        MWLine(CGPointMake(c.x + 0.93 * r * sin(a), c.y - 0.93 * r * cos(a)), CGPointMake(c.x + in * r * sin(a), c.y - in * r * cos(a)), r * 0.015, [ink colorWithAlphaComponent:(i % 5) ? 0.35 : 1]);
    }
    if (nums) for (int n = 1; n <= 12; n++) {
        double a = n * M_PI / 6.0;
        MWTx([NSString stringWithFormat:@"%d", n], c.x + 0.68 * r * sin(a) - 14, c.y - 0.68 * r * cos(a) - r * 0.13, 28, r * 0.21, 0.3, ink, NSTextAlignmentCenter);
    }
    double mn = d.minute + d.second / 60.0, hr = (d.hour % 12) + mn / 60.0;
    double ang[3] = {hr * M_PI / 6.0, mn * M_PI / 30.0, d.second * M_PI / 30.0}, len[3] = {0.48, 0.78, 0.84}, wid[3] = {0.09, 0.07, 0.025};
    for (int k = 0; k < 3; k++) MWLine(c, CGPointMake(c.x + len[k] * r * sin(ang[k]), c.y - len[k] * r * cos(ang[k])), wid[k] * r, k == 2 ? orange : ink);
    MWDot(c.x, c.y, r * 0.06, orange);
}

@implementation MWWidgetView

// 0 = petit, 1 = moyen, 2 = grand
- (NSInteger)family {
    if (self.left + self.right == 0) return 0;
    return (self.up + self.down) ? 2 : 1;
}

- (NSString *)now:(NSString *)fmt {
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale currentLocale];
    f.dateFormat = fmt;
    return [f stringFromDate:[NSDate date]];
}

- (void)month:(CGFloat)x y:(CGFloat)y w:(CGFloat)w line:(CGFloat)lh size:(CGFloat)size {
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:[NSDate date]];
    NSInteger today = c.day;
    c.day = 1;
    NSDate *first = [cal dateFromComponents:c];
    NSInteger lead = ([cal component:NSCalendarUnitWeekday fromDate:first] - cal.firstWeekday + 7) % 7;
    NSInteger nb = [cal rangeOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitMonth forDate:first].length;
    NSArray *sym = [[[NSDateFormatter alloc] init] veryShortWeekdaySymbols];
    CGFloat cw = w / 7.0;
    UIColor *ink = MWRGB(0.07, 0.07, 0.07);
    for (NSInteger i = 0; i < 7; i++) MWTx(sym[(i + cal.firstWeekday - 1) % 7], x + i * cw, y, cw, size, 0.4, [UIColor grayColor], NSTextAlignmentCenter);
    for (NSInteger d = 1; d <= nb; d++) {
        NSInteger k = lead + d - 1;
        CGFloat cx = x + (k % 7) * cw, cy = y + (k / 7 + 1) * lh;
        if (d == today) {
            [MWRGB(1.0, 0.23, 0.19) setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(cx + cw / 2 - size * 0.8, cy + size * 0.6 - size * 0.8, size * 1.6, size * 1.6)] fill];
        }
        MWTx([NSString stringWithFormat:@"%ld", (long)d], cx, cy, cw, size, 0.3, d == today ? [UIColor whiteColor] : ink, NSTextAlignmentCenter);
    }
}

- (void)quad:(CGFloat)y radius:(CGFloat)r {
    NSArray *n = @[@"Paris", @"New York", @"Tokyo", @"Dakar"], *z = @[@"Europe/Paris", @"America/New_York", @"Asia/Tokyo", @"Africa/Dakar"];
    for (int i = 0; i < 4; i++) {
        CGFloat x = 16 + 83 * i + 41.5;
        NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        cal.timeZone = [NSTimeZone timeZoneWithName:z[i]];
        NSInteger h = [cal component:NSCalendarUnitHour fromDate:[NSDate date]];
        MWClock(CGPointMake(x, y + r), r, z[i], h < 6 || h > 17, NO);
        MWTx(n[i], x - 41, y + 2 * r + 8, 82, 12, 0.4, MWA(1, 1), NSTextAlignmentCenter);
        NSInteger dh = ([cal.timeZone secondsFromGMT] - [[NSTimeZone localTimeZone] secondsFromGMT]) / 3600;
        MWTx([NSString stringWithFormat:@"%+ld h", (long)dh], x - 41, y + 2 * r + 24, 82, 12, 0, MWA(1, 0.5), NSTextAlignmentCenter);
    }
}
- (void)events:(CGRect)r max:(NSUInteger)max {
    NSArray *list = self.events;
    if (!list.count) { MWTx(MWL(@"Aucun événement"), r.origin.x, r.origin.y, r.size.width, 13, 0.3, [UIColor grayColor], NSTextAlignmentLeft); return; }
    NSArray *cols = @[MWRGB(1.0, 0.58, 0.0), MWRGB(0.20, 0.78, 0.35), MWRGB(0.0, 0.48, 1.0)];
    for (NSUInteger i = 0; i < list.count && i < max; i++) {
        CGFloat y = r.origin.y + i * 40;
        UIColor *c = cols[i % 3];
        MWBox(CGRectMake(r.origin.x, y, r.size.width, 36), 5, [c colorWithAlphaComponent:0.14]);
        MWBox(CGRectMake(r.origin.x, y, 4, 36), 2, c);
        MWTx(list[i][0], r.origin.x + 10, y + 2, r.size.width - 14, 13, 0.4, MWA(0, 1), NSTextAlignmentLeft);
        MWTx(list[i][1], r.origin.x + 10, y + 19, r.size.width - 14, 11, 0, MWA(0, 0.55), NSTextAlignmentLeft);
    }
}

- (void)paint:(NSInteger)f {
    NSString *t = self.type;
    BOOL S = (f == 0), M = (f == 1), L = (f == 2);
    UIColor *white = MWA(1, 1), *ink = MWA(0, 1), *dim = MWA(1, 0.6), *grey = [UIColor grayColor], *red = MWRGB(1.0, 0.23, 0.19), *orange = MWRGB(1.0, 0.62, 0.04);
    NSTextAlignment LT = NSTextAlignmentLeft, CT = NSTextAlignmentCenter, RT = NSTextAlignmentRight;
    NSString *title = [[MWTypeTitle(t) componentsSeparatedByString:@"  "] lastObject];
    NSString *dayName = [[self now:@"EEEE"] uppercaseString], *dom = [self now:@"d"];
    if (MWIsWeatherType(t)) {
        NSDictionary *d = self.data;
        NSArray *days = d[@"days"], *hours = d[@"hours"];
        BOOL prev = [t isEqualToString:@"previsions"], list = prev && !L;
        MWTx([(gCity ?: kMWCity) stringByAppendingString:@" ➤"], 16, 14, 180, 14, 0.4, white, LT);
        CGFloat y = 40;
        if (!list) {
            MWTx(d[@"temp"] ? [NSString stringWithFormat:@"%d°", MWT([d[@"temp"] doubleValue])] : @"--°", 16, 32, 140, 46, -0.6, white, LT);
            NSString *cond = d[@"temp"] ? MWText([d[@"code"] intValue]) : (self.status ?: MWL(@"Chargement..."));
            NSString *hl = d[@"max"] ? [NSString stringWithFormat:@"↑%d° ↓%d°", MWT([d[@"max"] doubleValue]), MWT([d[@"min"] doubleValue])] : @"";
            if (d[@"temp"]) MWIcon([d[@"code"] intValue], [d[@"day"] intValue] != 0, S ? 16 : 322, S ? 92 : 14, 26);
            MWTx(cond, S ? 16 : 180, S ? 122 : 44, S ? 144 : 168, 13, 0.4, white, S ? LT : RT);
            MWTx(hl, S ? 16 : 180, S ? 140 : 62, S ? 144 : 168, 13, 0.4, white, S ? LT : RT);
            if (!S && !prev) {
                CGFloat hy = L ? 106 : 90;
                for (NSUInteger i = 0; i < hours.count && i < 6; i++) {
                    CGFloat x = 16 + i * 55.3;
                    MWTx(hours[i][0], x, hy, 55, 12, 0.4, dim, CT);
                    MWIcon([hours[i][1] intValue], [hours[i][3] boolValue], x + 17, hy + 17, 22);
                    MWTx(hours[i][2], x, hy + 42, 55, 14, 0.4, white, CT);
                }
            }
            if (!L && !(M && prev)) return;
            y = L ? (prev ? 100 : 178) : 40;
        }
        double lo = 99, hi = -99;
        for (NSDictionary *x in days) { lo = MIN(lo, [x[@"mn"] doubleValue]); hi = MAX(hi, [x[@"mx"] doubleValue]); }
        double span = MAX(1.0, hi - lo);
        CGFloat w = S ? 170 : 364, lh = list ? (S ? 29 : 30) : 32;
        for (NSUInteger i = 0; i < days.count && i < (list ? 4 : 6); i++, y += lh) {
            NSDictionary *x = days[i];
            MWTx(x[@"d"], 16, y + 4, 40, 13, 0.4, white, LT);
            MWIcon([x[@"c"] intValue], YES, 58, y + 2, 22);
            MWTx([NSString stringWithFormat:@"%d°", MWT([x[@"mx"] doubleValue])], w - 50, y + 4, 34, 13, 0.4, white, RT);
            if (S) continue;
            MWTx([NSString stringWithFormat:@"%d°", MWT([x[@"mn"] doubleValue])], 90, y + 4, 34, 13, 0.4, dim, LT);
            MWBox(CGRectMake(126, y + 11, 182, 4), 2, MWA(0, 0.2));
            CGFloat a = 182 * ([x[@"mn"] doubleValue] - lo) / span, b = 182 * ([x[@"mx"] doubleValue] - lo) / span;
            MWBox(CGRectMake(126 + a, y + 11, MAX(4, b - a), 4), 2, orange);
        }
    } else if ([t isEqualToString:@"musique"]) {
        CGRect a = S ? CGRectMake(16, 16, 78, 78) : (M ? CGRectMake(16, 16, 138, 138) : CGRectMake(84, 16, 196, 196));
        CGContextSaveGState(UIGraphicsGetCurrentContext());
        [[UIBezierPath bezierPathWithRoundedRect:a cornerRadius:12] addClip];
        [(UIImage *)(self.data[@"art"] ?: MWNoteArt()) drawInRect:a];
        CGContextRestoreGState(UIGraphicsGetCurrentContext());
        CGFloat x = M ? 170 : 16, y = S ? 108 : (M ? 24 : 228), w = S ? 138 : (M ? 178 : 332);
        MWTx(self.data[@"title"] ?: MWL(@"Musique"), x, y, w, 14, 0.4, white, LT);
        MWTx(self.data[@"artist"] ?: MWL(@"Rien en lecture"), x, y + 19, w, 13, 0.3, dim, LT);
        if (!S) {
            MWBox(CGRectMake(x, y + 52, w, 4), 2, MWA(1, 0.3));
            MWBox(CGRectMake(x, y + 52, w * MIN(1.0, [self.data[@"prog"] doubleValue]), 4), 2, white);
        }
    } else if ([t isEqualToString:@"horlogeana"]) {
        if (M) [self quad:28 radius:34];
        else MWClock(CGPointMake(L ? 182 : 85, L ? 126 : 85), L ? 108 : 72, nil, NO, YES);
        if (L) [self quad:260 radius:31];
    } else if ([t isEqualToString:@"horloge"]) {
        NSString *now = [self now:MWTimeFormat()];
        if (M) {
            MWTx(now, 0, 30, 364, 74, 0.4, white, CT);
            MWTx([self now:MWDateTpl(@"EEEEdMMMM")], 0, 122, 364, 13, 0.3, dim, CT);
        } else {
            MWTx(gCity ?: kMWCity, 16, 14, 150, 14, 0.4, orange, LT);
            MWTx(now, 16, 52, 150, 34, 0.4, white, LT);
            MWTx([self now:MWDateTpl(@"EEEdMMM")], 16, 98, 150, 13, 0.3, dim, LT);
        }
        if (L) {
            NSDateFormatter *hf = [[NSDateFormatter alloc] init];
            hf.dateFormat = MWTimeFormat();
            NSMutableArray *rows = [NSMutableArray array];
            for (NSArray *c in @[@[@"Paris", @"Europe/Paris"], @[@"Londres", @"Europe/London"], @[@"New York", @"America/New_York"], @[@"Tokyo", @"Asia/Tokyo"], @[@"Dakar", @"Africa/Dakar"]]) {
                hf.timeZone = [NSTimeZone timeZoneWithName:c[1]];
                [rows addObject:@[c[0], [hf stringFromDate:[NSDate date]]]];
            }
            MWRows(rows, 5, 16, 140, 332, 30, white);
        }
    } else if ([t isEqualToString:@"date"]) {
        MWTx(dayName, 16, 14, 150, 14, 0.4, red, LT);
        MWTx(dom, 16, 32, 150, 46, -0.6, ink, LT);
        if (S) { if (self.events.count) [self events:CGRectMake(16, 100, 138, 40) max:1]; else MWTx(MWL(@"Aucun événement"), 16, 95, 150, 13, 0.3, grey, LT); }
        if (M) [self events:CGRectMake(190, 16, 158, 120) max:3];
        if (L) {
            [self events:CGRectMake(16, 98, 332, 120) max:3];
            NSCalendar *cal = [NSCalendar currentCalendar];
            NSInteger day = [cal ordinalityOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitYear forDate:[NSDate date]];
            NSInteger total = [cal rangeOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitYear forDate:[NSDate date]].length;
            MWRows(@[@[MWL(@"Semaine"), [NSString stringWithFormat:@"%ld", (long)[cal component:NSCalendarUnitWeekOfYear fromDate:[NSDate date]]]], @[MWL(@"Jour"), [NSString stringWithFormat:@"%ld", (long)day]], @[MWL(@"Restants"), [NSString stringWithFormat:@"%ld", (long)(total - day)]]], 3, 16, 232, 332, 34, ink);
        }
    } else if ([t isEqualToString:@"calendrier"]) {
        MWTx(dayName, 16, 14, 150, 14, 0.4, red, LT);
        MWTx(dom, 16, 32, 150, 46, -0.6, ink, LT);
        if (S) [self events:CGRectMake(16, 96, 138, 40) max:1];
        if (M) [self events:CGRectMake(190, 16, 158, 120) max:3];
        if (L) { [self events:CGRectMake(16, 96, 332, 80) max:2]; [self month:12 y:196 w:340 line:28 size:12]; }
    } else if ([t isEqualToString:@"mois"]) {
        if (M) {
            MWTx(dayName, 16, 14, 150, 14, 0.4, red, LT);
            MWTx(dom, 16, 32, 150, 46, -0.6, ink, LT);
            MWTx(self.events.count ? self.events[0][0] : MWL(@"Rien aujourd'hui"), 16, 100, 150, 13, 0.3, grey, LT);
        }
        MWTx([[self now:@"MMMM"] uppercaseString], M ? 188 : 16, 14, 140, 14, 0.4, red, LT);
        [self month:(M ? 184 : 12) y:38 w:(M ? 168 : (S ? 146 : 340)) line:(L ? 48 : 19) size:(L ? 17 : 11)];
    } else if ([t isEqualToString:@"batterie"]) {
        UIDevice *dv = [UIDevice currentDevice];
        BOOL chg = dv.batteryState == UIDeviceBatteryStateCharging || dv.batteryState == UIDeviceBatteryStateFull;
        NSMutableArray *devs = [NSMutableArray arrayWithObject:@[dv.model, @(MAX(0.0, dv.batteryLevel)), @0]];
        for (NSDictionary *b in MWBTDevices()) {
            BOOL watch = [[b[@"name"] lowercaseString] rangeOfString:@"watch"].location != NSNotFound;
            [devs addObject:@[b[@"name"], @([b[@"level"] intValue] / 100.0), @(watch ? 2 : 1)]];
        }
        while (devs.count < 4) [devs addObject:@[@"—", @0, devs.count == 1 ? @1 : (devs.count == 2 ? @2 : @3)]];
        for (int i = 0; i < 4; i++) {
            double p = [devs[i][1] doubleValue];
            CGFloat x = S ? 48 + (i % 2) * 74 : 50 + i * 88, y = S ? 48 + (i / 2) * 74 : (M ? 68 : 72), r = S ? 29 : 31;
            MWRing(x, y, r, p, (p <= 0.2 && !(chg && i == 0)) ? red : MWRGB(0.20, 0.78, 0.35), nil);
            MWDevice([devs[i][2] intValue], x, y, 1.2);
            NSString *pc = p > 0 ? [NSString stringWithFormat:@"%d %%", (int)lround(p * 100)] : @"—";
            if (!S) MWTx(pc, x - 40, y + 46, 80, 17, 0.3, ink, CT);
            if (L) MWRows(@[@[devs[i][0], pc]], 1, 16, 180 + i * 44, 332, 40, ink);
        }
    } else if ([t isEqualToString:@"stockage"] || [t isEqualToString:@"memoire"]) {
        BOOL sto = [t isEqualToString:@"stockage"];
        double total = 0, libre = 0;
        if (sto) {
            NSDictionary *a = [[NSFileManager defaultManager] attributesOfFileSystemForPath:@"/var/mobile" error:nil];
            total = [a[NSFileSystemSize] doubleValue];
            libre = [a[NSFileSystemFreeSize] doubleValue];
        } else {
            total = (double)[NSProcessInfo processInfo].physicalMemory;
            libre = (double)MWFreeRAM();
        }
        double p = total > 0 ? 1.0 - libre / total : 0, u = sto ? 1073741824.0 : 1048576.0;
        NSString *unit = sto ? MWL(@"Go") : MWL(@"Mo"), *fmt = sto ? @"%.1f %@" : @"%.0f %@";
        NSString *big = [NSString stringWithFormat:fmt, libre / u, unit], *pc = [NSString stringWithFormat:@"%d%%", (int)lround(p * 100)];
        UIColor *col = sto ? MWRGB(0.0, 0.48, 1.0) : MWRGB(1.0, 0.58, 0.0);
        MWTx(sto ? title : MWL(@"Mémoire"), 16, 14, 150, 14, 0.4, col, LT);
        MWTx(big, 16, 34, 150, 34, 0.4, ink, LT);
        MWTx([NSString stringWithFormat:@"%@ %.0f %@", MWL(@"libres sur"), total / u, unit], 16, 76, 150, 13, 0.3, grey, LT);
        NSArray *rows = @[@[MWL(@"Utilisé"), [NSString stringWithFormat:fmt, (total - libre) / u, unit]], @[MWL(@"Libre"), big], @[MWL(@"Total"), [NSString stringWithFormat:fmt, total / u, unit]]];
        if (S) MWRing(122, 122, 28, p, col, pc);
        if (M) MWRows(rows, 3, 190, 24, 158, 32, ink);
        if (L) { MWRing(182, 190, 68, p, col, pc); MWRows(rows, 3, 16, 280, 332, 30, ink); }
    } else if ([t isEqualToString:@"lune"]) {
        double ph = fmod(([[NSDate date] timeIntervalSince1970] / 86400.0 - 10962.7597) / 29.530588853, 1.0);
        if (ph < 0) ph += 1.0;
        double lit = (1.0 - cos(2.0 * M_PI * ph)) / 2.0;
        NSString *pc = [NSString stringWithFormat:@"%d %%", (int)lround(lit * 100.0)];
        NSString *nm = (ph < 0.03 || ph > 0.97) ? MWL(@"Nouvelle lune") : (fabs(ph - 0.5) < 0.03 ? MWL(@"Pleine lune") : (ph < 0.5 ? MWL(@"Lune croissante") : MWL(@"Lune décroissante")));
        CGPoint c = CGPointMake(S ? 85 : (M ? 272 : 182), S ? 68 : (M ? 85 : 248));
        CGFloat r = S ? 50 : (M ? 66 : 100);
        MWDot(c.x, c.y, r, MWRGB(0.91, 0.91, 0.93));
        // ombre : demi-disque + ellipse du terminateur
        CGContextRef g = UIGraphicsGetCurrentContext();
        CGContextSaveGState(g);
        CGContextTranslateCTM(g, c.x, c.y);
        if (ph > 0.5) CGContextScaleCTM(g, -1, 1);
        UIBezierPath *sh = [UIBezierPath bezierPath];
        double k = cos(2.0 * M_PI * (ph > 0.5 ? 1.0 - ph : ph));
        for (int i = 0; i <= 40; i++) { double a = -M_PI_2 + M_PI * i / 40.0; CGPoint q = CGPointMake(-r * cos(a), r * sin(a)); if (i) [sh addLineToPoint:q]; else [sh moveToPoint:q]; }
        for (int i = 40; i >= 0; i--) { double a = -M_PI_2 + M_PI * i / 40.0; [sh addLineToPoint:CGPointMake(k * r * cos(a), r * sin(a))]; }
        [MWRGB(0.20, 0.20, 0.22) setFill];
        [sh fill];
        CGContextRestoreGState(g);
        if (S) MWTx(pc, 0, 132, 170, 15, 0.4, white, CT);
        else {
            MWTx(nm, 16, 14, 190, 14, 0.4, white, LT);
            MWTx(pc, 16, 34, 150, 34, 0.4, white, LT);
            MWTx(MWL(@"illuminée"), 16, 76, 150, 13, 0.3, dim, LT);
        }
    } else if ([t isEqualToString:@"decompte"]) {
        NSCalendar *cal = [NSCalendar currentCalendar];
        NSDateComponents *c = [cal components:(NSCalendarUnitEra | NSCalendarUnitYear) fromDate:[NSDate date]];
        c.year += 1; c.month = 1; c.day = 1;
        NSInteger n = [cal components:NSCalendarUnitDay fromDate:[cal startOfDayForDate:[NSDate date]] toDate:[cal dateFromComponents:c] options:0].day;
        NSInteger total = [cal rangeOfUnit:NSCalendarUnitDay inUnit:NSCalendarUnitYear forDate:[NSDate date]].length;
        MWTx([MWL(@"Nouvel An") uppercaseString], 16, 14, 150, 14, 0.4, red, LT);
        MWTx([NSString stringWithFormat:@"%ld", (long)n], 16, 32, 150, 46, -0.6, ink, LT);
        MWTx(n <= 1 ? MWL(@"jour restant") : MWL(@"jours restants"), 16, 90, 150, 13, 0.3, grey, LT);
        if (!S) {
            MWBox(CGRectMake(16, 122, 332, 4), 2, MWA(0.5, 0.25));
            MWBox(CGRectMake(16, 122, 332.0 * (total - n) / total, 4), 2, red);
            MWTx([NSString stringWithFormat:@"%ld %@ %ld", (long)(total - n), MWL(@"jours sur"), (long)total], 16, 134, 250, 13, 0.3, grey, LT);
        }
        if (L) MWTx(@"🎆", 0, 210, 364, 100, 0, ink, CT);
    } else if ([t isEqualToString:@"rappels"]) {
        NSArray *list = self.items;
        MWTx([NSString stringWithFormat:@"%lu", (unsigned long)list.count], 16, 10, 100, 34, 0.4, ink, LT);
        MWTx(title, 16, M ? 52 : 50, 130, 14, 0.4, MWRGB(0.0, 0.48, 1.0), LT);
        CGFloat x = M ? 170 : 16, y = S ? 76 : (M ? 20 : 86), lh = L ? 40 : (M ? 30 : 23);
        for (NSUInteger i = 0; i < list.count && i < (L ? 7 : (M ? 4 : 3)); i++, y += lh) {
            UIBezierPath *o = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(x, y + 2, 14, 14)];
            o.lineWidth = 1.5;
            [MWA(0.6, 1) setStroke];
            [o stroke];
            MWTx(list[i][0], x + 22, y, (S ? 154 : 348) - x - 22, 13, 0, ink, LT);
        }
    } else if ([t isEqualToString:@"notes"]) {
        MWBox(CGRectMake(0, 0, S ? 170 : 364, 36), 0, MWRGB(1.0, 0.80, 0.16));
        MWTx([@"📁 " stringByAppendingString:title], 16, 9, 150, 14, 0.4, white, LT);
        for (NSUInteger i = 0; i < self.items.count && i < (L ? 6 : 2); i++) {
            CGFloat y = 46 + i * 54;
            MWTx(self.items[i][0], 16, y, S ? 140 : 332, 13, 0.4, ink, LT);
            MWTx(self.items[i][1], 16, y + 20, S ? 140 : 332, 11, 0, grey, LT);
            MWBox(CGRectMake(16, y + 42, S ? 138 : 332, 1), 0, MWA(0.5, 0.2));
        }
    } else if ([t isEqualToString:@"actus"]) {
        UIColor *pink = MWRGB(1.0, 0.18, 0.33);
        MWTx(MWL(@"À la une"), 16, 14, 150, 14, 0.4, pink, LT);
        for (NSUInteger i = 0; i < self.items.count && i < (L ? 5 : (M ? 2 : 1)); i++) {
            CGFloat y = 42 + i * 62;
            MWTx(@"franceinfo", 16, y, 100, 10, 0.4, pink, LT);
            [(NSString *)self.items[i][0] drawInRect:CGRectMake(16, y + 15, S ? 140 : 272, S ? 90 : 36) withAttributes:@{NSFontAttributeName: MWSysFont(13, 0.4), NSForegroundColorAttributeName: ink}];
            if (!S) MWBox(CGRectMake(300, y, 48, 48), 9, MWRGB(0.61, 0.67, 0.75));
        }
    } else if ([t hasPrefix:@"app:"]) {
        NSString *bid = [t substringFromIndex:4];
        CGRect r = CGRectMake(16, 16, 60, 60);
        CGContextSaveGState(UIGraphicsGetCurrentContext());
        [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:13] addClip];
        [MWAppIcon(bid) drawInRect:r];
        CGContextRestoreGState(UIGraphicsGetCurrentContext());
        NSString *bg = MWAppBadge(bid);
        MWTx(bg ?: @"0", 16, 88, 140, 34, 0.4, ink, LT);
        MWTx(MWL(@"notification(s)"), 16, 130, 140, 13, 0.3, grey, LT);
    } else if ([t isEqualToString:@"photo"]) {
        CGFloat h = L ? 382 : 170;
        if (self.photoView.image) {
            MWTx(MWL(@"Souvenirs"), 16, h - 52, 300, 14, 0.4, white, LT);
            MWTx([self now:MWDateTpl(@"dMMM")], 16, h - 33, 300, 13, 0.3, white, LT);
        } else {
            MWTx(@"📷", 0, h / 2 - 50, S ? 170 : 364, 44, 0, white, CT);
            MWTx(MWL(@"Touche pour choisir une photo"), 6, h / 2 + 22, S ? 158 : 352, 12, 0, white, CT);
        }
    }
}

- (void)redraw {
    CGSize b = self.bounds.size;
    if (b.width < 10 || b.height < 10) return;
    NSInteger f = [self family];
    CGFloat dw = f ? 364 : 170, dh = f == 2 ? 382 : 170;
    CGFloat s = MIN(b.width / dw, b.height / dh);
    CGPoint o = CGPointMake((b.width - dw * s) / 2, (b.height - dh * s) / 2);
    UIGraphicsBeginImageContextWithOptions(b, NO, 0);
    CGContextTranslateCTM(UIGraphicsGetCurrentContext(), o.x, o.y);
    CGContextScaleCTM(UIGraphicsGetCurrentContext(), s, s);
    @try { [self paint:f]; } @catch (...) {}
    self.canvas.image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    self.canvas.frame = self.bounds;
    // boutons musique : moyen (colonne de droite) et grand
    NSArray *btns = self.prevBtn ? @[self.prevBtn, self.playBtn, self.nextBtn] : nil;
    for (NSUInteger i = 0; i < btns.count; i++) {
        UIButton *bt = btns[i];
        bt.hidden = (f == 0);
        CGFloat x = (f == 1 ? 204 : 127) + i * 40, y = f == 1 ? 104 : 310;
        bt.frame = CGRectMake(o.x + x * s, o.y + y * s, 30 * s, 30 * s);
    }
}

- (UIButton *)musicButton:(int)glyph tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setImage:MWGlyph(glyph) forState:UIControlStateNormal];
    b.imageView.contentMode = UIViewContentModeScaleAspectFit;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
    b.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
    b.tag = tag;
    [b addTarget:gMgr action:@selector(musicTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}

// poignee d'angle facon iOS 18
- (UIView *)makeHandle {
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
    h.tag = 901;
    CAShapeLayer *l = [CAShapeLayer layer];
    l.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(14, 14) radius:20 startAngle:0 endAngle:M_PI_2 clockwise:YES].CGPath;
    l.fillColor = [UIColor clearColor].CGColor;
    l.strokeColor = [UIColor colorWithWhite:0.6 alpha:0.95].CGColor;
    l.lineWidth = 4.5;
    l.lineCap = kCALineCapRound;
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
    // seulement 3 tailles (petit, moyen, grand) ; les widgets d'apps restent petits
    BOOL app = [type hasPrefix:@"app:"];
    BOOL wide = !app && left + right > 0, tall = wide && up + down > 0;
    self.gridCols = 4;
    self.pCol = self.pRow = self.lCol = self.lRow = -1;
    self.col = col - MAX(0, left);
    self.row = row - MAX(0, up);
    self.right = wide ? 1 : 0;
    self.down = tall ? 1 : 0;
    self.layer.cornerRadius = 22.0;
    self.layer.masksToBounds = YES;

    UIColor *a = MWRGB(1.0, 1.0, 1.0), *b = MWRGB(0.98, 0.98, 0.99);
    if ([type isEqualToString:@"meteo"]) { a = MWRGB(0.18, 0.44, 0.77); b = MWRGB(0.47, 0.68, 0.91); }
    else if ([type isEqualToString:@"previsions"]) { a = MWRGB(0.33, 0.39, 0.51); b = MWRGB(0.55, 0.61, 0.71); }
    else if ([type isEqualToString:@"musique"]) { a = MWRGB(0.99, 0.36, 0.45); b = MWRGB(0.78, 0.12, 0.27); }
    else if ([type hasPrefix:@"horloge"] || [type isEqualToString:@"lune"]) a = b = MWRGB(0.11, 0.11, 0.12);
    else if ([type isEqualToString:@"photo"]) { a = MWRGB(0.42, 0.44, 0.52); b = MWRGB(0.22, 0.23, 0.30); }
    self.grad = [CAGradientLayer layer];
    self.grad.colors = @[(id)a.CGColor, (id)b.CGColor];
    [self.layer addSublayer:self.grad];

    if ([type isEqualToString:@"photo"]) {
        self.photoView = [[UIImageView alloc] init];
        self.photoView.contentMode = UIViewContentModeScaleAspectFill;
        self.photoView.clipsToBounds = YES;
        [self addSubview:self.photoView];
    }
    self.canvas = [[UIImageView alloc] init];
    [self addSubview:self.canvas];
    if ([type isEqualToString:@"musique"]) {
        self.prevBtn = [self musicButton:0 tag:1];
        self.playBtn = [self musicButton:1 tag:2];
        self.nextBtn = [self musicButton:3 tag:3];
    }

    self.delButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.delButton.frame = CGRectMake(6, 6, 28, 28);
    self.delButton.backgroundColor = [UIColor colorWithWhite:0.55 alpha:0.9];
    self.delButton.layer.cornerRadius = 14.0;
    [self.delButton setTitle:@"\u2212" forState:UIControlStateNormal];
    [self.delButton addTarget:gMgr action:@selector(deleteTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.delButton.hidden = YES;
    [self addSubview:self.delButton];
    if (!app) self.handleBR = [self makeHandle];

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

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.grad.frame = self.bounds;
    self.photoView.frame = self.bounds;
    self.handleBR.frame = CGRectMake(self.bounds.size.width - 44, self.bounds.size.height - 44, 44, 44);
    [CATransaction commit];
    [self redraw];
}

- (void)applyInfo:(NSDictionary *)info stale:(BOOL)stale {
    self.data = info;
    [self redraw];
}

- (void)showStatus:(NSString *)s {
    self.status = s;
    [self redraw];
}

- (void)applyPhoto {
    self.photoView.image = self.photoPath.length ? MWLoadScaled(self.photoPath, 700) : nil;
    [self redraw];
}

- (void)refreshMusic {
    if (!gMRGetInfo) { [self redraw]; return; }
    __weak MWWidgetView *ws = self;
    gMRGetInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        MWWidgetView *w = ws;
        if (!w) return;
        @try {
            if (![info isKindOfClass:[NSDictionary class]]) info = @{};
            NSMutableDictionary *d = [NSMutableDictionary dictionary];
            NSString *t = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
            NSString *a = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
            NSNumber *du = info[@"kMRMediaRemoteNowPlayingInfoDuration"];
            NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            NSNumber *rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
            if ([t isKindOfClass:[NSString class]] && t.length) d[@"title"] = t;
            if ([a isKindOfClass:[NSString class]] && a.length) d[@"artist"] = a;
            NSNumber *el = info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"];
            if (du.doubleValue > 0) d[@"prog"] = @(el.doubleValue / du.doubleValue);
            UIImage *im = [art isKindOfClass:[NSData class]] ? [UIImage imageWithData:art] : nil;
            if (im) d[@"art"] = im;
            [w.playBtn setImage:MWGlyph(rate.doubleValue > 0.01 ? 2 : 1) forState:UIControlStateNormal];
            w.data = d;
            [w redraw];
        } @catch (...) {}
    });
}

- (void)refresh {
    if ([self.type isEqualToString:@"musique"]) { [self refreshMusic]; return; }
    [self redraw];
    BOOL ev = [self.type isEqualToString:@"date"] || [self.type isEqualToString:@"mois"] || [self.type isEqualToString:@"calendrier"];
    if (!ev && !MWIsInfoType(self.type)) return;
    double now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.stamp < ([self.type isEqualToString:@"actus"] ? 300.0 : 10.0)) return;
    self.stamp = now;
    NSString *t = ev ? @"calendrier" : self.type;
    __weak MWWidgetView *ws = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        NSArray *rows = nil;
        @try { rows = MWInfoRows(t); } @catch (...) {}
        dispatch_async(dispatch_get_main_queue(), ^{
            MWWidgetView *w = ws;
            if (!w) return;
            if (ev) w.events = rows;
            else w.items = rows ?: @[@[MWL(@"Indisponible"), @""]];
            [w redraw];
        });
    });
}

- (void)prime {
    if (MWIsWeatherType(self.type)) {
        NSDictionary *c = [NSDictionary dictionaryWithContentsOfFile:kMWCache];
        if ([c isKindOfClass:[NSDictionary class]] && c[@"temp"]) [self applyInfo:c stale:YES];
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
        [NSString stringWithFormat:@"https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current_weather=true&daily=weathercode,temperature_2m_max,temperature_2m_min&hourly=temperature_2m,weathercode&timezone=auto", gLat, gLon],
        [NSString stringWithFormat:@"http://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current_weather=true&daily=weathercode,temperature_2m_max,temperature_2m_min&hourly=temperature_2m,weathercode&timezone=auto", gLat, gLon],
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

// rotation : chaque orientation garde ses positions, sans chevauchement ni widget hors ecran
static void MWArrange(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv || lv.bounds.size.width < 50.0) return;
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    BOOL change = NO;
    for (MWWidgetView *w in pg.widgets) if (w.gridCols != cols) change = YES;
    if (!change) return;
    BOOL occ[64] = {NO};
    for (MWWidgetView *w in pg.widgets) {
        if (w.gridCols != cols) {
            if (w.gridCols == 5) { w.lCol = w.col; w.lRow = w.row; } else { w.pCol = w.col; w.pRow = w.row; }
            NSInteger c = cols == 5 ? w.lCol : w.pCol, r = cols == 5 ? w.lRow : w.pRow;
            if (c < 0 || r < 0) { NSInteger i = w.row * w.gridCols + w.col; c = i % cols; r = i / cols; }
            w.col = c;
            w.row = r;
            w.gridCols = cols;
        }
        NSInteger ww = w.right + 1, hh = w.down + 1, bc = -1, br = -1, best = 1000;
        for (NSInteger r = 0; r + hh <= rows; r++) {
            for (NSInteger c = 0; c + ww <= cols; c++) {
                BOOL libre = YES;
                for (NSInteger y = r; y < r + hh; y++) for (NSInteger x = c; x < c + ww; x++) if (occ[y * cols + x]) libre = NO;
                NSInteger dist = labs((long)(c - w.col)) + labs((long)(r - w.row));
                if (libre && dist < best) { best = dist; bc = c; br = r; }
            }
        }
        if (bc < 0) continue;
        w.col = bc;
        w.row = br;
        for (NSInteger y = br; y < br + hh; y++) for (NSInteger x = bc; x < bc + ww; x++) occ[y * cols + x] = YES;
    }
}

// ou va l'icone numero i : i-eme case libre ; les icones en trop (page pleine) vont sur les cases des widgets
static NSUInteger MWMappedIndex(MWPage *pg, NSUInteger i) {
    UIView *lv = pg.host;
    if (!lv) return i;
    NSInteger cols = MWCols(lv), rows = MWMaxRows(lv);
    NSInteger total = cols * rows;
    if (total <= 0 || total > 64 || !pg.widgets.count) return i;
    MWArrange(pg);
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
    MWArrange(pg);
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
                NSInteger pc = w.gridCols == 4 ? w.col : w.pCol, pr = w.gridCols == 4 ? w.row : w.pRow;
                if (pc >= 0) { dd[@"col"] = @(pc); dd[@"row"] = @(pr); dd[@"pc"] = @(pc); }
                dd[@"lc"] = @(w.gridCols == 5 ? w.col : w.lCol);
                dd[@"lr"] = @(w.gridCols == 5 ? w.row : w.lRow);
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
                if ([e isKindOfClass:[NSDictionary class]] && e[@"lc"]) { nd[@"lc"] = e[@"lc"]; nd[@"lr"] = e[@"lr"]; }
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

static void MWAddType(MWPage *pg, NSString *type, NSInteger fam) {
    UIView *lv = pg.host;
    if (!lv || pg.widgets.count >= kMWMax) return;
    for (MWWidgetView *w in pg.widgets) { if ([w.type isEqualToString:type] && ![type isEqualToString:@"photo"]) return; }
    NSInteger cols = MWCols(lv), maxRows = MWMaxRows(lv);
    NSInteger fc = -1, fr = -1;
    for (NSInteger r = 0; r < maxRows && fc < 0; r++) {
        for (NSInteger c = 0; c < cols; c++) {
            if (MWRectFree(pg, nil, c, r, c + (fam > 0), r + (fam == 2))) { fc = c; fr = r; break; }
        }
    }
    if (fc < 0) return;
    MWWidgetView *nw = [[MWWidgetView alloc] initWithType:type col:fc row:fr up:0 down:(fam == 2) left:0 right:(fam > 0)];
    nw.gridCols = cols;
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
    CGFloat ph = 10.0 + 52.0 + (gPushAPI ? 66.0 : 0.0) + 10.0;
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
    if (gPushAPI) {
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

// Galerie facon iOS 18 : liste a gauche, apercus a glisser (petit, moyen, grand), bouton bleu « Ajouter »
static void MWShowPicker(MWPage *pg) {
    UIView *lv = pg.host;
    if (!lv) return;
    MWDismissPicker();
    gPickerPage = pg;
    NSArray *types = MWAllTypes();
    if (!gSelected || ![types containsObject:gSelected]) gSelected = types[0];
    UIViewAutoresizing flex = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIView *dim = [[UIView alloc] initWithFrame:lv.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    dim.autoresizingMask = flex;
    UIButton *bg = [UIButton buttonWithType:UIButtonTypeCustom];
    bg.frame = dim.bounds;
    bg.autoresizingMask = flex;
    [bg addTarget:gMgr action:@selector(dismissPicker) forControlEvents:UIControlEventTouchUpInside];
    [dim addSubview:bg];

    CGFloat pw = MIN(640.0, lv.bounds.size.width - 40.0), ph = MIN(560.0, lv.bounds.size.height - 60.0);
    CGFloat side = 200.0, rw = pw - side;
    UIVisualEffectView *panel = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    panel.frame = CGRectMake(0, 0, pw, ph);
    panel.center = CGPointMake(CGRectGetMidX(lv.bounds), CGRectGetMidY(lv.bounds));
    panel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    panel.layer.cornerRadius = 28.0;
    panel.clipsToBounds = YES;
    [dim addSubview:panel];

    UIScrollView *list = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 0, side, ph)];
    list.tag = 1;
    list.delegate = gMgr;
    list.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.25];
    list.contentSize = CGSizeMake(side, 24 + types.count * 44);
    [panel.contentView addSubview:list];
    CGFloat y = 12;
    for (NSString *t in types) {
        UIButton *rb = [UIButton buttonWithType:UIButtonTypeCustom];
        rb.frame = CGRectMake(8, y, side - 16, 40);
        rb.layer.cornerRadius = 10.0;
        if ([t isEqualToString:gSelected]) rb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
        rb.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        rb.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 4);
        [rb setTitle:MWTypeTitle(t) forState:UIControlStateNormal];
        rb.titleLabel.font = [UIFont systemFontOfSize:15];
        rb.accessibilityIdentifier = t;
        [rb addTarget:gMgr action:@selector(selectTapped:) forControlEvents:UIControlEventTouchUpInside];
        [list addSubview:rb];
        y += 44;
    }
    list.contentOffset = CGPointMake(0, MIN(gListY, MAX(0, list.contentSize.height - ph)));

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(side + 16, 20, rw - 32, 30)];
    title.text = [[MWTypeTitle(gSelected) componentsSeparatedByString:@"  "] lastObject];
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textAlignment = NSTextAlignmentCenter;
    [panel.contentView addSubview:title];

    NSInteger n = [gSelected hasPrefix:@"app:"] ? 1 : 3;
    UIScrollView *pages = [[UIScrollView alloc] initWithFrame:CGRectMake(side, 60, rw, ph - 160)];
    pages.tag = 2;
    pages.delegate = gMgr;
    pages.pagingEnabled = YES;
    pages.showsHorizontalScrollIndicator = NO;
    pages.contentSize = CGSizeMake(rw * n, ph - 160);
    [panel.contentView addSubview:pages];
    CGSize sizes[3] = {CGSizeMake(170, 170), CGSizeMake(364, 170), CGSizeMake(364, 382)};
    for (NSInteger f = 0; f < n; f++) {
        UIView *page = [[UIView alloc] initWithFrame:CGRectMake(rw * f, 0, rw, ph - 160)];
        page.accessibilityIdentifier = gSelected;
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:gMgr action:@selector(rowHold:)];
        lp.minimumPressDuration = 0.3;
        [page addGestureRecognizer:lp];
        MWWidgetView *v = [[MWWidgetView alloc] initWithType:gSelected col:0 row:0 up:0 down:(f == 2) left:0 right:(f > 0)];
        v.userInteractionEnabled = NO;
        CGFloat k = MIN(1.0, MIN((rw - 32) / sizes[f].width, (ph - 170) / sizes[f].height));
        v.bounds = CGRectMake(0, 0, sizes[f].width * k, sizes[f].height * k);
        v.center = CGPointMake(rw / 2, (ph - 160) / 2);
        [page addSubview:v];
        [pages addSubview:page];
        [v prime];
    }

    gDots = [[UIPageControl alloc] initWithFrame:CGRectMake(side, ph - 98, rw, 24)];
    gDots.numberOfPages = n;
    [panel.contentView addSubview:gDots];
    UIButton *add = [UIButton buttonWithType:UIButtonTypeCustom];
    add.frame = CGRectMake(side + (rw - 230) / 2, ph - 68, 230, 46);
    add.backgroundColor = MWRGB(0.0, 0.48, 1.0);
    add.layer.cornerRadius = 23.0;
    [add setTitle:[@"+  " stringByAppendingString:MWL(@"Ajouter le widget")] forState:UIControlStateNormal];
    add.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    add.accessibilityIdentifier = gSelected;
    [add addTarget:gMgr action:@selector(pickTapped:) forControlEvents:UIControlEventTouchUpInside];
    [panel.contentView addSubview:add];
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
        NSInteger nr = MWCLAMP(w.i0right + dc, 0, 1), nd = MWCLAMP(w.i0down + dr, 0, 1);
        if (nd) nr = 1;   // pas de taille « haute » : petit, moyen ou grand
        if ((nd != w.down || nr != w.right) && MWRectFree(pg, w, w.col, w.row, w.col + nr, w.row + nd)) {
            w.down = nd; w.right = nr;
            [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0.5 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ MWLayout(pg); [w layoutIfNeeded]; } completion:nil];
            MWRelayoutIcons(pg);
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
    NSInteger fam = gDots.currentPage;
    MWDismissPicker();
    if (t && pg) MWAddType(pg, t, fam);
}

- (void)selectTapped:(UIButton *)b {
    gSelected = [b.accessibilityIdentifier copy];
    if (gPickerPage) MWShowPicker(gPickerPage);
}

- (void)scrollViewDidScroll:(UIScrollView *)sv {
    if (sv.tag == 1) gListY = sv.contentOffset.y;
    else if (sv.tag == 2 && sv.bounds.size.width > 0) gDots.currentPage = (NSInteger)lround(sv.contentOffset.x / sv.bounds.size.width);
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
        MWAddType(pg, g.view.accessibilityIdentifier, gDots.currentPage);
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
        MWAddType(pg, t, 0);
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
        if (MWIsWeatherType(w.type)) [w redraw];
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
                    if (d[@"lc"]) { w.lCol = [d[@"lc"] integerValue]; w.lRow = [d[@"lr"] integerValue]; }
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
    if (gBypass || !gPush || !gPages) return %orig;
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
    MWLog([NSString stringWithFormat:@"MeteoWidget 5.0.0 charge (placement des icones: %d)", (int)gPushAPI]);
}
