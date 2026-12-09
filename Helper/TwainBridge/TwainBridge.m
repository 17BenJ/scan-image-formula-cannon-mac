/*
 * TwainBridge — pont TWAIN de ScanDuo.
 *
 * Petit exécutable Intel (x86_64) embarqué dans l'application. Il charge le gestionnaire de
 * sources TWAIN de macOS (TWAIN.framework), ouvre le pilote du scanner (pour le Canon
 * imageFORMULA DR-C225 II : /Library/Image Capture/TWAIN Data Sources/DRC225.ds, binaire Intel),
 * règle la numérisation, récupère les images et les écrit en TIFF sans perte.
 *
 * Il ne simule jamais de numérisation : sans pilote ou sans scanner, il renvoie une erreur.
 *
 * Usage :
 *   TwainBridge list
 *   TwainBridge diagnose [--source NOM]
 *   TwainBridge scan --source NOM --out DOSSIER [--prefix P] [--dpi N] [--mode color|gray|bw]
 *                    [--duplex 0|1] [--paper auto|a4|a5|a6|b5|letter|legal|card]
 *                    [--brightness -1000..1000] [--contrast -1000..1000] [--deskew 0|1] [--count N]
 *                    [--ui 0|1]   (1 : affiche la fenêtre de réglages du pilote ; la numérisation part de là)
 *
 * Sortie de « list » et « scan » : un objet JSON par ligne sur la sortie standard.
 *   {"event":"source","name":"Canon DR-C225 TWAIN",...}
 *   {"event":"status","message":"..."}        {"event":"warning","message":"..."}
 *   {"event":"journal","line":"CAP_DUPLEXENABLED (0x1013) ← 1 : accepté ; valeur en vigueur 1"}
 *   {"event":"applied","brightness":true,"contrast":true}
 *   {"event":"page","index":1,"path":"/.../p_0001.tiff","width":2480,"height":3508,"dpi":300}
 *   {"event":"error","code":"no_paper","message":"..."}
 *   {"event":"done","pages":4}
 * Sortie de « diagnose » : rapport en texte lisible.
 *
 * SIGINT ou SIGTERM interrompt proprement la numérisation en cours.
 */

#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <signal.h>
#include "twain_min.h"

#pragma mark - État global

static DSMENTRYPROC gDSM = NULL;
static NSString *gDSMPath = nil;
static TW_IDENTITY gApp;
static TW_IDENTITY gSrc;
static BOOL gDSMOpen = NO;
static BOOL gDSOpen = NO;
static BOOL gDSEnabled = NO;
static BOOL gFinished = NO;
static BOOL gTransferStarted = NO;
static volatile sig_atomic_t gCancel = 0;

/* Fonctions de poignées Carbon (CoreServices), résolues à l'exécution. */
typedef char **(*NewHandleProc)(long);
typedef void (*HandleProc)(char **);
typedef long (*GetHandleSizeProc)(char **);
static NewHandleProc pNewHandle = NULL;
static HandleProc pDisposeHandle = NULL;
static HandleProc pHLock = NULL;
static HandleProc pHUnlock = NULL;
static GetHandleSizeProc pGetHandleSize = NULL;

/* Options de numérisation. */
static NSString *gOptSource = nil;
static NSString *gOptOutDir = nil;
static NSString *gOptPrefix = @"page_";
static NSString *gOptPaper = @"a4";
static NSString *gOptMode = @"color";
static int gOptDPI = 300;
static BOOL gOptDuplex = NO;
static int gOptBrightness = 0;
static int gOptContrast = 0;
static BOOL gOptDeskew = YES;
static int gOptCount = -1;
/* YES : la fenêtre de réglages du pilote est affichée et la numérisation est lancée depuis cette fenêtre. */
static BOOL gOptShowUI = NO;

/* Déroulement de la numérisation. */
static int gPageIndex = 0;
static int gXferMech = TWSX_MEMORY;
static int gPixelFlavor = TWPF_CHOCOLATE;
static int gBitOrder = TWBO_MSBFIRST;
static NSString *gFailCode = nil;
static NSString *gFailMessage = nil;
static NSDate *gEnableDate = nil;
static dispatch_source_t gWatchdog = nil;

/* Vérification du format des pages reçues. */
static BOOL gAutoPaperUnconfirmed = NO;   /* détection automatique demandée, non confirmée par le pilote */
static BOOL gAllPagesStandardSize = YES;  /* toutes les pages reçues ont exactement un format standard */
static NSString *gStandardSizeName = nil;
static double gExpectedWidthMM = 0;       /* format fixe demandé (0 = aucun) */
static double gExpectedHeightMM = 0;
static int gPagesOffExpectedSize = 0;
static double gFirstPageWidthMM = 0;
static double gFirstPageHeightMM = 0;

static void transfer_next(void);
static void complete_scan(void);
static void note_page_size(size_t width, size_t height, double xDPI, double yDPI);
static void report_page_sizes(void);

#pragma mark - Sortie

static void emit(NSDictionary *event) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:event options:0 error:nil];
    if (data == nil) return;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void emit_status(NSString *message) {
    emit(@{@"event": @"status", @"message": message});
}

static void emit_warning(NSString *message) {
    emit(@{@"event": @"warning", @"message": message});
}

static void emit_error(NSString *code, NSString *message) {
    emit(@{@"event": @"error", @"code": code, @"message": message});
}

/* Journal des échanges avec le pilote : conservé par l'application et joint au diagnostic. */
static void journal(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void journal(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    emit(@{@"event": @"journal", @"line": line});
}

static void say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    fputs(line.UTF8String, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

#pragma mark - Chaînes TWAIN

/* Sur macOS, les chaînes TWAIN sont historiquement des chaînes Pascal (octet de longueur en tête).
   On accepte les deux conventions à la lecture. */
static NSString *string_from_tw(const unsigned char *s, size_t capacity) {
    if (s[0] == 0) return @"";
    size_t cLength = strnlen((const char *)s, capacity);
    /* (« pascal » est un mot réservé des en-têtes Apple : d'où le nom de cette variable.) */
    BOOL lengthPrefixed = (s[0] < 0x20) || ((size_t)s[0] < capacity && cLength == (size_t)s[0] + 1);
    NSString *result = nil;
    if (lengthPrefixed) {
        size_t length = s[0];
        if (length > capacity - 1) length = capacity - 1;
        result = [[NSString alloc] initWithBytes:s + 1 length:length encoding:NSMacOSRomanStringEncoding];
    } else {
        result = [[NSString alloc] initWithBytes:s length:cLength encoding:NSUTF8StringEncoding];
        if (result == nil) {
            result = [[NSString alloc] initWithBytes:s length:cLength encoding:NSMacOSRomanStringEncoding];
        }
    }
    return result ?: @"";
}

static void set_pascal_string(unsigned char *destination, size_t capacity, const char *text) {
    size_t length = strlen(text);
    if (length > capacity - 2) length = capacity - 2;
    memset(destination, 0, capacity);
    destination[0] = (unsigned char)length;
    memcpy(destination + 1, text, length);
}

#pragma mark - Chargement du gestionnaire de sources

static BOOL load_dsm(void) {
    if (gDSM != NULL) return YES;
    const char *paths[] = {
        "/System/Library/Frameworks/TWAIN.framework/TWAIN",
        "/System/Library/Frameworks/TWAIN.framework/Versions/A/TWAIN",
        "/System/Library/Frameworks/TWAIN.framework/Versions/Current/TWAIN",
        NULL
    };
    void *library = NULL;
    for (int i = 0; paths[i] != NULL && library == NULL; i++) {
        library = dlopen(paths[i], RTLD_NOW | RTLD_GLOBAL);
        if (library != NULL) gDSMPath = [NSString stringWithUTF8String:paths[i]];
    }
    if (library == NULL) return NO;
    gDSM = (DSMENTRYPROC)dlsym(library, "DSM_Entry");

    /* Gestion des poignées : fournie par CoreServices (lié à cet exécutable via Cocoa). */
    pNewHandle = (NewHandleProc)dlsym(RTLD_DEFAULT, "NewHandle");
    pDisposeHandle = (HandleProc)dlsym(RTLD_DEFAULT, "DisposeHandle");
    pHLock = (HandleProc)dlsym(RTLD_DEFAULT, "HLock");
    pHUnlock = (HandleProc)dlsym(RTLD_DEFAULT, "HUnlock");
    pGetHandleSize = (GetHandleSizeProc)dlsym(RTLD_DEFAULT, "GetHandleSize");
    return gDSM != NULL;
}

#pragma mark - Poignées

static TW_HANDLE handle_new(size_t size) {
    if (pNewHandle != NULL && pDisposeHandle != NULL) {
        return pNewHandle((long)size);
    }
    char **handle = (char **)malloc(sizeof(char *));
    if (handle == NULL) return NULL;
    *handle = (char *)calloc(1, size);
    return handle;
}

static void *handle_lock(TW_HANDLE handle) {
    if (handle == NULL) return NULL;
    if (pHLock != NULL) pHLock(handle);
    return *handle;
}

static void handle_unlock(TW_HANDLE handle) {
    if (handle != NULL && pHUnlock != NULL) pHUnlock(handle);
}

static void handle_free(TW_HANDLE handle) {
    if (handle == NULL) return;
    if (pNewHandle != NULL && pDisposeHandle != NULL) {
        pDisposeHandle(handle);
    } else {
        free(*handle);
        free(handle);
    }
}

static long handle_size(TW_HANDLE handle) {
    if (handle == NULL || pGetHandleSize == NULL) return -1;
    return pGetHandleSize(handle);
}

#pragma mark - Appels TWAIN

static TW_UINT16 dsm_manager(TW_UINT16 dat, TW_UINT16 msg, void *data) {
    return gDSM(&gApp, NULL, DG_CONTROL, dat, msg, (TW_MEMREF)data);
}

static TW_UINT16 dsm_source(TW_UINT32 dg, TW_UINT16 dat, TW_UINT16 msg, void *data) {
    return gDSM(&gApp, &gSrc, dg, dat, msg, (TW_MEMREF)data);
}

static TW_UINT16 source_condition(void) {
    TW_STATUS status;
    memset(&status, 0, sizeof(status));
    dsm_source(DG_CONTROL, DAT_STATUS, MSG_GET, &status);
    return status.ConditionCode;
}

static TW_UINT16 manager_condition(void) {
    TW_STATUS status;
    memset(&status, 0, sizeof(status));
    dsm_manager(DAT_STATUS, MSG_GET, &status);
    return status.ConditionCode;
}

static NSString *condition_name(TW_UINT16 cc) {
    switch (cc) {
        case TWCC_SUCCESS: return @"aucune erreur";
        case TWCC_BUMMER: return @"échec général du pilote";
        case TWCC_LOWMEMORY: return @"mémoire insuffisante";
        case TWCC_NODS: return @"source introuvable";
        case TWCC_MAXCONNECTIONS: return @"le scanner est déjà utilisé par une autre application";
        case TWCC_OPERATIONERROR: return @"erreur signalée par le pilote";
        case TWCC_BADCAP: return @"capacité inconnue";
        case TWCC_BADPROTOCOL: return @"opération non reconnue";
        case TWCC_BADVALUE: return @"valeur non acceptée";
        case TWCC_SEQERROR: return @"opération hors séquence";
        case TWCC_BADDEST: return @"destination inconnue";
        case TWCC_CAPUNSUPPORTED: return @"capacité non prise en charge";
        case TWCC_CAPBADOPERATION: return @"opération non permise sur cette capacité";
        case TWCC_CAPSEQERROR: return @"capacité dépendante d'un autre réglage";
        case TWCC_DENIED: return @"accès refusé";
        case TWCC_PAPERJAM: return @"bourrage papier";
        case TWCC_PAPERDOUBLEFEED: return @"double alimentation";
        case TWCC_FILEWRITEERROR: return @"erreur d'écriture";
        case TWCC_CHECKDEVICEONLINE: return @"scanner éteint ou débranché";
        case TWCC_INTERLOCK: return @"capot du scanner ouvert";
        case TWCC_NOMEDIA: return @"chargeur vide";
        default: return [NSString stringWithFormat:@"code %d", cc];
    }
}

#pragma mark - Valeurs de capacités

static size_t item_size(TW_UINT16 type) {
    switch (type) {
        case TWTY_INT8: case TWTY_UINT8: return 1;
        case TWTY_INT16: case TWTY_UINT16: case TWTY_BOOL: return 2;
        case TWTY_INT32: case TWTY_UINT32: case TWTY_FIX32: return 4;
        case TWTY_FRAME: return 16;
        case TWTY_STR32: return 34;
        case TWTY_STR64: return 66;
        case TWTY_STR128: return 130;
        case TWTY_STR255: return 256;
        default: return 0;
    }
}

static NSString *type_name(TW_UINT16 type) {
    switch (type) {
        case TWTY_INT8: return @"INT8";
        case TWTY_INT16: return @"INT16";
        case TWTY_INT32: return @"INT32";
        case TWTY_UINT8: return @"UINT8";
        case TWTY_UINT16: return @"UINT16";
        case TWTY_UINT32: return @"UINT32";
        case TWTY_BOOL: return @"BOOL";
        case TWTY_FIX32: return @"FIX32";
        case TWTY_FRAME: return @"FRAME";
        case TWTY_STR32: return @"STR32";
        case TWTY_STR64: return @"STR64";
        case TWTY_STR128: return @"STR128";
        case TWTY_STR255: return @"STR255";
        default: return [NSString stringWithFormat:@"type%d", type];
    }
}

static double fix32_to_double(TW_FIX32 value) {
    return (double)value.Whole + (double)value.Frac / 65536.0;
}

static TW_FIX32 double_to_fix32(double value) {
    TW_INT32 scaled = (TW_INT32)(value * 65536.0 + (value < 0 ? -0.5 : 0.5));
    TW_FIX32 result;
    result.Whole = (TW_INT16)(scaled >> 16);
    result.Frac = (TW_UINT16)(scaled & 0xffff);
    return result;
}

static double item_value(const TW_UINT8 *p, TW_UINT16 type) {
    switch (type) {
        case TWTY_INT8: { TW_INT8 v; memcpy(&v, p, 1); return v; }
        case TWTY_UINT8: { TW_UINT8 v; memcpy(&v, p, 1); return v; }
        case TWTY_INT16: { TW_INT16 v; memcpy(&v, p, 2); return v; }
        case TWTY_UINT16: case TWTY_BOOL: { TW_UINT16 v; memcpy(&v, p, 2); return v; }
        case TWTY_INT32: { TW_INT32 v; memcpy(&v, p, 4); return v; }
        case TWTY_UINT32: { TW_UINT32 v; memcpy(&v, p, 4); return v; }
        case TWTY_FIX32: { TW_FIX32 v; memcpy(&v, p, 4); return fix32_to_double(v); }
        default: return 0;
    }
}

static NSString *item_description(const TW_UINT8 *p, TW_UINT16 type) {
    switch (type) {
        case TWTY_FIX32:
            return [NSString stringWithFormat:@"%g", item_value(p, type)];
        case TWTY_FRAME: {
            TW_FRAME frame;
            memcpy(&frame, p, sizeof(frame));
            return [NSString stringWithFormat:@"(%g, %g, %g, %g)", fix32_to_double(frame.Left), fix32_to_double(frame.Top),
                    fix32_to_double(frame.Right), fix32_to_double(frame.Bottom)];
        }
        case TWTY_STR32: case TWTY_STR64: case TWTY_STR128: case TWTY_STR255:
            return [NSString stringWithFormat:@"\"%@\"", string_from_tw(p, item_size(type))];
        default:
            return [NSString stringWithFormat:@"%lld", (long long)item_value(p, type)];
    }
}

/* Règle une capacité avec une valeur unique. Renvoie le code de retour du pilote. */
static TW_UINT16 set_cap_rc(TW_UINT16 cap, TW_UINT16 type, double value) {
    TW_HANDLE handle = handle_new(sizeof(TW_ONEVALUE));
    if (handle == NULL) return TWRC_FAILURE;
    TW_ONEVALUE *one = (TW_ONEVALUE *)handle_lock(handle);
    if (one == NULL) { handle_free(handle); return TWRC_FAILURE; }
    memset(one, 0, sizeof(TW_ONEVALUE));
    one->ItemType = type;
    if (type == TWTY_FIX32) {
        TW_FIX32 fixed = double_to_fix32(value);
        memcpy(&one->Item, &fixed, sizeof(fixed));
    } else if (type == TWTY_INT8 || type == TWTY_INT16 || type == TWTY_INT32) {
        one->Item = (TW_UINT32)(TW_INT32)lround(value);
    } else {
        one->Item = (TW_UINT32)lround(value);
    }
    handle_unlock(handle);

    TW_CAPABILITY capability;
    memset(&capability, 0, sizeof(capability));
    capability.Cap = cap;
    capability.ConType = TWON_ONEVALUE;
    capability.hContainer = handle;
    TW_UINT16 rc = dsm_source(DG_CONTROL, DAT_CAPABILITY, MSG_SET, &capability);
    handle_free(handle);
    return rc;
}

/* Lit la valeur courante d'une capacité numérique. */
static BOOL get_cap_current(TW_UINT16 cap, double *value) {
    TW_CAPABILITY capability;
    memset(&capability, 0, sizeof(capability));
    capability.Cap = cap;
    capability.ConType = TWON_DONTCARE16;
    capability.hContainer = NULL;
    TW_UINT16 rc = dsm_source(DG_CONTROL, DAT_CAPABILITY, MSG_GETCURRENT, &capability);
    if (rc != TWRC_SUCCESS || capability.hContainer == NULL) return NO;

    BOOL ok = NO;
    TW_UINT8 *p = (TW_UINT8 *)handle_lock(capability.hContainer);
    if (p != NULL) {
        switch (capability.ConType) {
            case TWON_ONEVALUE: {
                TW_ONEVALUE *one = (TW_ONEVALUE *)p;
                *value = item_value((const TW_UINT8 *)&one->Item, one->ItemType);
                ok = YES;
                break;
            }
            case TWON_ENUMERATION: {
                TW_ENUMERATION *list = (TW_ENUMERATION *)p;
                size_t size = item_size(list->ItemType);
                if (size > 0 && list->CurrentIndex < list->NumItems) {
                    *value = item_value(list->ItemList + size * list->CurrentIndex, list->ItemType);
                    ok = YES;
                }
                break;
            }
            case TWON_RANGE: {
                TW_RANGE *range = (TW_RANGE *)p;
                *value = item_value((const TW_UINT8 *)&range->CurrentValue, range->ItemType);
                ok = YES;
                break;
            }
            case TWON_ARRAY: {
                TW_ARRAY *array = (TW_ARRAY *)p;
                if (array->NumItems > 0 && item_size(array->ItemType) > 0) {
                    *value = item_value(array->ItemList, array->ItemType);
                    ok = YES;
                }
                break;
            }
            default:
                break;
        }
    }
    handle_unlock(capability.hContainer);
    handle_free(capability.hContainer);
    return ok;
}

/* Description lisible de toutes les valeurs d'une capacité (pour le diagnostic). */
static NSString *describe_cap(TW_UINT16 cap) {
    TW_CAPABILITY capability;
    memset(&capability, 0, sizeof(capability));
    capability.Cap = cap;
    capability.ConType = TWON_DONTCARE16;
    capability.hContainer = NULL;
    TW_UINT16 rc = dsm_source(DG_CONTROL, DAT_CAPABILITY, MSG_GET, &capability);
    if (rc != TWRC_SUCCESS || capability.hContainer == NULL) {
        return [NSString stringWithFormat:@"lecture impossible (%@)", condition_name(source_condition())];
    }
    NSMutableString *text = [NSMutableString string];
    TW_UINT8 *p = (TW_UINT8 *)handle_lock(capability.hContainer);
    if (p != NULL) {
        switch (capability.ConType) {
            case TWON_ONEVALUE: {
                TW_ONEVALUE *one = (TW_ONEVALUE *)p;
                [text appendFormat:@"%@ = %@", type_name(one->ItemType), item_description((const TW_UINT8 *)&one->Item, one->ItemType)];
                break;
            }
            case TWON_ENUMERATION: {
                TW_ENUMERATION *list = (TW_ENUMERATION *)p;
                size_t size = item_size(list->ItemType);
                [text appendFormat:@"%@ parmi [", type_name(list->ItemType)];
                for (TW_UINT32 i = 0; size > 0 && i < list->NumItems && i < 200; i++) {
                    if (i > 0) [text appendString:@", "];
                    [text appendString:item_description(list->ItemList + size * i, list->ItemType)];
                    if (i == list->CurrentIndex) [text appendString:@"*"];
                }
                [text appendString:@"]  (* = valeur courante)"];
                break;
            }
            case TWON_RANGE: {
                TW_RANGE *range = (TW_RANGE *)p;
                [text appendFormat:@"%@ de %@ à %@ par pas de %@, courant %@", type_name(range->ItemType),
                 item_description((const TW_UINT8 *)&range->MinValue, range->ItemType),
                 item_description((const TW_UINT8 *)&range->MaxValue, range->ItemType),
                 item_description((const TW_UINT8 *)&range->StepSize, range->ItemType),
                 item_description((const TW_UINT8 *)&range->CurrentValue, range->ItemType)];
                break;
            }
            case TWON_ARRAY: {
                TW_ARRAY *array = (TW_ARRAY *)p;
                size_t size = item_size(array->ItemType);
                [text appendFormat:@"tableau %@ [", type_name(array->ItemType)];
                for (TW_UINT32 i = 0; size > 0 && i < array->NumItems && i < 400; i++) {
                    if (i > 0) [text appendString:@", "];
                    [text appendString:item_description(array->ItemList + size * i, array->ItemType)];
                }
                [text appendString:@"]"];
                break;
            }
            default:
                [text appendFormat:@"conteneur inconnu (%d)", capability.ConType];
                break;
        }
    }
    handle_unlock(capability.hContainer);
    handle_free(capability.hContainer);
    return text;
}

static NSString *cap_name(TW_UINT16 cap) {
    switch (cap) {
        case CAP_XFERCOUNT: return @"CAP_XFERCOUNT";
        case ICAP_COMPRESSION: return @"ICAP_COMPRESSION";
        case ICAP_PIXELTYPE: return @"ICAP_PIXELTYPE";
        case ICAP_UNITS: return @"ICAP_UNITS";
        case ICAP_XFERMECH: return @"ICAP_XFERMECH";
        case CAP_FEEDERENABLED: return @"CAP_FEEDERENABLED";
        case CAP_FEEDERLOADED: return @"CAP_FEEDERLOADED";
        case CAP_SUPPORTEDCAPS: return @"CAP_SUPPORTEDCAPS";
        case CAP_AUTOFEED: return @"CAP_AUTOFEED";
        case CAP_INDICATORS: return @"CAP_INDICATORS";
        case CAP_PAPERDETECTABLE: return @"CAP_PAPERDETECTABLE";
        case CAP_UICONTROLLABLE: return @"CAP_UICONTROLLABLE";
        case CAP_DEVICEONLINE: return @"CAP_DEVICEONLINE";
        case CAP_AUTOSCAN: return @"CAP_AUTOSCAN";
        case CAP_DUPLEX: return @"CAP_DUPLEX";
        case CAP_DUPLEXENABLED: return @"CAP_DUPLEXENABLED";
        case ICAP_AUTOBRIGHT: return @"ICAP_AUTOBRIGHT";
        case ICAP_BRIGHTNESS: return @"ICAP_BRIGHTNESS";
        case ICAP_CONTRAST: return @"ICAP_CONTRAST";
        case ICAP_ORIENTATION: return @"ICAP_ORIENTATION";
        case ICAP_PHYSICALWIDTH: return @"ICAP_PHYSICALWIDTH";
        case ICAP_PHYSICALHEIGHT: return @"ICAP_PHYSICALHEIGHT";
        case ICAP_FRAMES: return @"ICAP_FRAMES";
        case ICAP_XRESOLUTION: return @"ICAP_XRESOLUTION";
        case ICAP_YRESOLUTION: return @"ICAP_YRESOLUTION";
        case ICAP_BITORDER: return @"ICAP_BITORDER";
        case ICAP_PIXELFLAVOR: return @"ICAP_PIXELFLAVOR";
        case ICAP_PLANARCHUNKY: return @"ICAP_PLANARCHUNKY";
        case ICAP_ROTATION: return @"ICAP_ROTATION";
        case ICAP_SUPPORTEDSIZES: return @"ICAP_SUPPORTEDSIZES";
        case ICAP_THRESHOLD: return @"ICAP_THRESHOLD";
        case ICAP_BITDEPTH: return @"ICAP_BITDEPTH";
        case ICAP_UNDEFINEDIMAGESIZE: return @"ICAP_UNDEFINEDIMAGESIZE";
        case ICAP_AUTODISCARDBLANKPAGES: return @"ICAP_AUTODISCARDBLANKPAGES";
        case ICAP_AUTOMATICBORDERDETECTION: return @"ICAP_AUTOMATICBORDERDETECTION";
        case ICAP_AUTOMATICDESKEW: return @"ICAP_AUTOMATICDESKEW";
        case ICAP_AUTOMATICROTATE: return @"ICAP_AUTOMATICROTATE";
        case ICAP_AUTOSIZE: return @"ICAP_AUTOSIZE";
        default:
            return [NSString stringWithFormat:(cap >= 0x8000 ? @"CAPACITÉ PROPRE AU PILOTE 0x%04x" : @"capacité 0x%04x"), cap];
    }
}

#pragma mark - Réglage vérifié des capacités

/* Résultat d'un réglage : réponse du pilote et valeur réellement en vigueur ensuite. */
typedef struct {
    TW_UINT16 rc;        /* code de retour de MSG_SET */
    TW_UINT16 cc;        /* code de condition lorsque rc != TWRC_SUCCESS */
    BOOL hasCurrent;     /* la valeur courante a pu être relue */
    double current;
} CapResult;

/* Le pilote a répondu favorablement (éventuellement en ajustant la valeur). */
static BOOL cap_ok(CapResult result) {
    return result.rc == TWRC_SUCCESS || result.rc == TWRC_CHECKSTATUS;
}

/* La valeur voulue est bien en vigueur. La valeur relue fait foi ; à défaut, la réponse du pilote. */
static BOOL cap_is(CapResult result, double wanted) {
    if (result.hasCurrent) return fabs(result.current - wanted) < 0.01;
    return cap_ok(result);
}

/* Règle une capacité, relit sa valeur et consigne le tout dans le journal. */
static CapResult apply_cap(TW_UINT16 cap, TW_UINT16 type, double value) {
    CapResult result;
    memset(&result, 0, sizeof(result));
    result.rc = set_cap_rc(cap, type, value);
    if (result.rc != TWRC_SUCCESS) result.cc = source_condition();
    result.hasCurrent = get_cap_current(cap, &result.current);

    NSString *answer;
    if (result.rc == TWRC_SUCCESS) answer = @"accepté";
    else if (result.rc == TWRC_CHECKSTATUS) answer = @"accepté avec ajustement";
    else answer = [NSString stringWithFormat:@"refusé (%@)", condition_name(result.cc)];
    NSString *readBack = result.hasCurrent
        ? [NSString stringWithFormat:@"valeur en vigueur %g", result.current]
        : @"valeur non relisible";
    journal(@"%@ (0x%04x) ← %g : %@ ; %@", cap_name(cap), cap, value, answer, readBack);
    return result;
}

/* Consigne la valeur courante d'une capacité sans la modifier. */
static void journal_current(TW_UINT16 cap) {
    double value = 0;
    if (get_cap_current(cap, &value)) journal(@"%@ (0x%04x) = %g", cap_name(cap), cap, value);
    else journal(@"%@ (0x%04x) : non lisible (%@)", cap_name(cap), cap, condition_name(source_condition()));
}

#pragma mark - Session TWAIN

static void setup_app_identity(void) {
    memset(&gApp, 0, sizeof(gApp));
    gApp.Id = NULL;
    gApp.Version.MajorNum = 1;
    gApp.Version.MinorNum = 0;
    gApp.Version.Language = TWLG_FRENCH;
    gApp.Version.Country = TWCY_FRANCE;
    set_pascal_string(gApp.Version.Info, sizeof(gApp.Version.Info), "1.0");
    gApp.ProtocolMajor = TWON_PROTOCOLMAJOR;
    gApp.ProtocolMinor = TWON_PROTOCOLMINOR;
    gApp.SupportedGroups = DG_CONTROL | DG_IMAGE;
    set_pascal_string(gApp.Manufacturer, sizeof(gApp.Manufacturer), "ScanDuo");
    set_pascal_string(gApp.ProductFamily, sizeof(gApp.ProductFamily), "ScanDuo");
    set_pascal_string(gApp.ProductName, sizeof(gApp.ProductName), "ScanDuo");
}

static BOOL open_dsm(void) {
    if (gDSMOpen) return YES;
    setup_app_identity();
    TW_UINT16 rc = dsm_manager(DAT_PARENT, MSG_OPENDSM, NULL);
    gDSMOpen = (rc == TWRC_SUCCESS);
    return gDSMOpen;
}

/* Énumère les sources installées. */
static NSArray<NSValue *> *enumerate_sources(void) {
    NSMutableArray<NSValue *> *sources = [NSMutableArray array];
    TW_IDENTITY identity;
    memset(&identity, 0, sizeof(identity));
    TW_UINT16 rc = dsm_manager(DAT_IDENTITY, MSG_GETFIRST, &identity);
    while (rc == TWRC_SUCCESS && sources.count < 64) {
        [sources addObject:[NSValue valueWithBytes:&identity objCType:@encode(TW_IDENTITY)]];
        memset(&identity, 0, sizeof(identity));
        rc = dsm_manager(DAT_IDENTITY, MSG_GETNEXT, &identity);
    }
    return sources;
}

static TW_IDENTITY identity_from_value(NSValue *value) {
    TW_IDENTITY identity;
    [value getValue:&identity];
    return identity;
}

/* Choisit la source : nom exact, sinon nom contenant le texte, sinon un DR-C225, sinon la première. */
static BOOL find_source(NSString *wanted, TW_IDENTITY *found) {
    NSArray<NSValue *> *sources = enumerate_sources();
    if (sources.count == 0) return NO;
    if (wanted.length > 0) {
        for (NSValue *value in sources) {
            TW_IDENTITY identity = identity_from_value(value);
            if ([string_from_tw(identity.ProductName, sizeof(identity.ProductName)) isEqualToString:wanted]) {
                *found = identity;
                return YES;
            }
        }
        for (NSValue *value in sources) {
            TW_IDENTITY identity = identity_from_value(value);
            NSString *name = string_from_tw(identity.ProductName, sizeof(identity.ProductName));
            if ([name rangeOfString:wanted options:NSCaseInsensitiveSearch].location != NSNotFound) {
                *found = identity;
                return YES;
            }
        }
        return NO;
    }
    for (NSValue *value in sources) {
        TW_IDENTITY identity = identity_from_value(value);
        NSString *name = string_from_tw(identity.ProductName, sizeof(identity.ProductName));
        if ([name rangeOfString:@"DR-C225" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            *found = identity;
            return YES;
        }
    }
    *found = identity_from_value(sources.firstObject);
    return YES;
}

/* Ferme tout proprement puis quitte. */
static void finish(int code) {
    if (gFinished) return;
    gFinished = YES;
    if (gDSEnabled) {
        TW_USERINTERFACE ui;
        memset(&ui, 0, sizeof(ui));
        dsm_source(DG_CONTROL, DAT_USERINTERFACE, MSG_DISABLEDS, &ui);
        gDSEnabled = NO;
    }
    if (gDSOpen) {
        dsm_manager(DAT_IDENTITY, MSG_CLOSEDS, &gSrc);
        gDSOpen = NO;
    }
    if (gDSMOpen) {
        dsm_manager(DAT_PARENT, MSG_CLOSEDSM, NULL);
        gDSMOpen = NO;
    }
    fflush(stdout);
    exit(code);
}

#pragma mark - Commande « list »

static void run_list(void) {
    if (!load_dsm()) {
        emit_error(@"no_dsm", @"TWAIN.framework est introuvable sur ce Mac.");
        finish(2);
    }
    if (!open_dsm()) {
        emit_error(@"no_dsm", [NSString stringWithFormat:@"Impossible d'ouvrir le gestionnaire de sources TWAIN (%@).",
                               condition_name(manager_condition())]);
        finish(2);
    }
    for (NSValue *value in enumerate_sources()) {
        TW_IDENTITY identity = identity_from_value(value);
        emit(@{
            @"event": @"source",
            @"name": string_from_tw(identity.ProductName, sizeof(identity.ProductName)),
            @"manufacturer": string_from_tw(identity.Manufacturer, sizeof(identity.Manufacturer)),
            @"family": string_from_tw(identity.ProductFamily, sizeof(identity.ProductFamily)),
            @"version": [NSString stringWithFormat:@"%d.%d", identity.Version.MajorNum, identity.Version.MinorNum],
        });
    }
    finish(0);
}

#pragma mark - Commande « diagnose »

static void run_diagnose(void) {
#if defined(__x86_64__)
    say(@"TwainBridge 1.0 — architecture x86_64 (Intel)");
#else
    say(@"TwainBridge 1.0 — architecture non Intel : le pilote Canon ne pourra pas être chargé");
#endif
    if (!load_dsm()) {
        say(@"TWAIN.framework : INTROUVABLE (%s)", dlerror() ?: "aucun détail");
        finish(2);
    }
    say(@"TWAIN.framework : chargé depuis %@", gDSMPath);
    say(@"Gestion des poignées : %@", (pNewHandle && pDisposeHandle && pGetHandleSize) ? @"disponible" : @"INDISPONIBLE (mode de secours)");
    say(@"Tailles des structures : TW_IDENTITY=%lu TW_CAPABILITY=%lu TW_ONEVALUE=%lu TW_IMAGEINFO=%lu TW_IMAGEMEMXFER=%lu TW_USERINTERFACE=%lu",
        sizeof(TW_IDENTITY), sizeof(TW_CAPABILITY), sizeof(TW_ONEVALUE), sizeof(TW_IMAGEINFO), sizeof(TW_IMAGEMEMXFER), sizeof(TW_USERINTERFACE));

    if (!open_dsm()) {
        say(@"Ouverture du gestionnaire de sources : ÉCHEC (%@)", condition_name(manager_condition()));
        finish(2);
    }
    say(@"Ouverture du gestionnaire de sources : OK");

    NSArray<NSValue *> *sources = enumerate_sources();
    say(@"Sources TWAIN trouvées : %lu", (unsigned long)sources.count);
    for (NSValue *value in sources) {
        TW_IDENTITY identity = identity_from_value(value);
        say(@"  - « %@ » | fabricant « %@ » | famille « %@ » | version %d.%d (%@) | protocole TWAIN %d.%d",
            string_from_tw(identity.ProductName, sizeof(identity.ProductName)),
            string_from_tw(identity.Manufacturer, sizeof(identity.Manufacturer)),
            string_from_tw(identity.ProductFamily, sizeof(identity.ProductFamily)),
            identity.Version.MajorNum, identity.Version.MinorNum,
            string_from_tw(identity.Version.Info, sizeof(identity.Version.Info)),
            identity.ProtocolMajor, identity.ProtocolMinor);
    }
    if (sources.count == 0) {
        say(@"Aucune source : installez le pilote TWAIN du scanner (dossier /Library/Image Capture/TWAIN Data Sources).");
        finish(3);
    }

    if (!find_source(gOptSource ?: @"", &gSrc)) {
        say(@"Source demandée « %@ » introuvable.", gOptSource);
        finish(3);
    }
    NSString *name = string_from_tw(gSrc.ProductName, sizeof(gSrc.ProductName));
    say(@"");
    say(@"Ouverture de la source « %@ »…", name);
    TW_UINT16 rc = dsm_manager(DAT_IDENTITY, MSG_OPENDS, &gSrc);
    if (rc != TWRC_SUCCESS) {
        say(@"Ouverture de la source : ÉCHEC (%@). Le scanner est-il allumé, branché en USB, et libre (CaptureOnTouch fermé) ?",
            condition_name(manager_condition()));
        finish(4);
    }
    gDSOpen = YES;
    say(@"Ouverture de la source : OK");

    double value = 0;
    if (get_cap_current(CAP_DEVICEONLINE, &value)) say(@"Scanner en ligne : %@", value != 0 ? @"oui" : @"non");
    if (get_cap_current(CAP_FEEDERLOADED, &value)) say(@"Papier dans le chargeur : %@", value != 0 ? @"oui" : @"non");

    say(@"");
    say(@"Capacités déclarées par le pilote :");
    TW_CAPABILITY capability;
    memset(&capability, 0, sizeof(capability));
    capability.Cap = CAP_SUPPORTEDCAPS;
    capability.ConType = TWON_DONTCARE16;
    rc = dsm_source(DG_CONTROL, DAT_CAPABILITY, MSG_GET, &capability);
    NSMutableArray<NSNumber *> *caps = [NSMutableArray array];
    if (rc == TWRC_SUCCESS && capability.hContainer != NULL) {
        TW_UINT8 *p = (TW_UINT8 *)handle_lock(capability.hContainer);
        if (p != NULL && capability.ConType == TWON_ARRAY) {
            TW_ARRAY *array = (TW_ARRAY *)p;
            size_t size = item_size(array->ItemType);
            for (TW_UINT32 i = 0; size > 0 && i < array->NumItems && i < 1000; i++) {
                [caps addObject:@((int)item_value(array->ItemList + size * i, array->ItemType))];
            }
        }
        handle_unlock(capability.hContainer);
        handle_free(capability.hContainer);
    } else {
        say(@"  (liste indisponible : %@) — interrogation des capacités usuelles", condition_name(source_condition()));
        int usual[] = { CAP_XFERCOUNT, ICAP_COMPRESSION, ICAP_PIXELTYPE, ICAP_UNITS, ICAP_XFERMECH, CAP_FEEDERENABLED,
            CAP_FEEDERLOADED, CAP_AUTOFEED, CAP_INDICATORS, CAP_UICONTROLLABLE, CAP_DUPLEX, CAP_DUPLEXENABLED,
            ICAP_BRIGHTNESS, ICAP_CONTRAST, ICAP_XRESOLUTION, ICAP_YRESOLUTION, ICAP_PIXELFLAVOR, ICAP_SUPPORTEDSIZES,
            ICAP_BITDEPTH, ICAP_UNDEFINEDIMAGESIZE, ICAP_AUTODISCARDBLANKPAGES, ICAP_AUTOMATICBORDERDETECTION,
            ICAP_AUTOMATICDESKEW, ICAP_AUTOSIZE };
        for (size_t i = 0; i < sizeof(usual) / sizeof(usual[0]); i++) [caps addObject:@(usual[i])];
    }
    for (NSNumber *number in caps) {
        TW_UINT16 cap = (TW_UINT16)number.intValue;
        if (cap == CAP_SUPPORTEDCAPS) continue;
        say(@"  %@ (0x%04x) : %@", cap_name(cap), cap, describe_cap(cap));
    }
    say(@"");
    say(@"Diagnostic terminé.");
    finish(0);
}

#pragma mark - Construction et écriture des images

static BOOL write_tiff(CGImageRef image, NSString *path, int dpi) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.tiff"), 1, NULL);
    if (destination == NULL) return NO;
    NSMutableDictionary *properties = [NSMutableDictionary dictionary];
    /* Compression LZW : sans perte. */
    properties[(__bridge NSString *)kCGImagePropertyTIFFDictionary] = @{ (__bridge NSString *)kCGImagePropertyTIFFCompression: @5 };
    if (dpi > 0) {
        properties[(__bridge NSString *)kCGImagePropertyDPIWidth] = @(dpi);
        properties[(__bridge NSString *)kCGImagePropertyDPIHeight] = @(dpi);
    }
    CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)properties);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return ok;
}

/* Construit une image à partir des lignes brutes reçues en transfert mémoire. */
static CGImageRef image_from_raw(NSData *pixels, size_t width, size_t bytesPerRow, int bitsPerPixel) {
    if (width == 0 || bytesPerRow == 0) return NULL;
    size_t height = pixels.length / bytesPerRow;
    if (height == 0) return NULL;

    NSData *data = pixels;
    size_t outBitsPerPixel = 8;
    size_t outBytesPerRow = bytesPerRow;
    CGColorSpaceRef colorSpace = NULL;

    if (bitsPerPixel == 24) {
        if (bytesPerRow < width * 3) return NULL;
        outBitsPerPixel = 24;
        colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    } else if (bitsPerPixel == 8) {
        if (bytesPerRow < width) return NULL;
        if (gPixelFlavor == TWPF_VANILLA) {
            NSMutableData *inverted = [pixels mutableCopy];
            unsigned char *bytes = inverted.mutableBytes;
            for (NSUInteger i = 0; i < inverted.length; i++) bytes[i] = (unsigned char)(255 - bytes[i]);
            data = inverted;
        }
        colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    } else if (bitsPerPixel == 1) {
        if (bytesPerRow < (width + 7) / 8) return NULL;
        /* Le noir et blanc 1 bit est développé en 8 bits pour la suite du traitement. */
        NSMutableData *expanded = [NSMutableData dataWithLength:width * height];
        unsigned char *out = expanded.mutableBytes;
        const unsigned char *in = pixels.bytes;
        /* « Chocolate » : 0 = noir ; « vanilla » : 0 = blanc. */
        unsigned char one = (gPixelFlavor == TWPF_CHOCOLATE) ? 255 : 0;
        unsigned char zero = (unsigned char)(255 - one);
        for (size_t y = 0; y < height; y++) {
            const unsigned char *row = in + y * bytesPerRow;
            unsigned char *outRow = out + y * width;
            for (size_t x = 0; x < width; x++) {
                int shift = (gBitOrder == TWBO_LSBFIRST) ? (int)(x & 7) : 7 - (int)(x & 7);
                outRow[x] = ((row[x >> 3] >> shift) & 1) ? one : zero;
            }
        }
        data = expanded;
        outBytesPerRow = width;
        colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    } else {
        return NULL;
    }
    if (colorSpace == NULL) return NULL;

    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGImageRef image = NULL;
    if (provider != NULL) {
        image = CGImageCreate(width, height, 8, outBitsPerPixel, outBytesPerRow, colorSpace,
                              (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false, kCGRenderingIntentDefault);
        CGDataProviderRelease(provider);
    }
    CGColorSpaceRelease(colorSpace);
    return image;
}

/* Décode des données d'image encodées (JPEG, TIFF, PICT, BMP…) avec ImageIO. */
static CGImageRef image_from_encoded(NSData *data) {
    if (data.length == 0) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (source == NULL) return NULL;
    CGImageRef image = NULL;
    if (CGImageSourceGetCount(source) > 0) {
        image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    }
    CFRelease(source);
    return image;
}

/* Transfert par tampons mémoire (mode privilégié : format de données sans ambiguïté). */
static CGImageRef transfer_memory(const TW_IMAGEINFO *info, TW_UINT16 *resultCode) {
    TW_SETUPMEMXFER setup;
    memset(&setup, 0, sizeof(setup));
    TW_UINT16 rc = dsm_source(DG_CONTROL, DAT_SETUPMEMXFER, MSG_GET, &setup);
    TW_UINT32 size = 0;
    if (rc == TWRC_SUCCESS) {
        size = setup.Preferred;
        if (size == 0 || size == TWON_DONTCARE32) size = setup.MaxBufSize;
        if (size == 0 || size == TWON_DONTCARE32) size = setup.MinBufSize;
        if (setup.MinBufSize != TWON_DONTCARE32 && size < setup.MinBufSize) size = setup.MinBufSize;
    }
    if (size == 0 || size == TWON_DONTCARE32) size = 1024 * 1024;

    void *buffer = malloc(size);
    if (buffer == NULL) { *resultCode = TWRC_FAILURE; return NULL; }

    NSMutableData *pixels = [NSMutableData data];
    TW_UINT32 bytesPerRow = 0;
    TW_UINT32 columns = 0;
    TW_UINT16 compression = TWCP_NONE;

    for (;;) {
        TW_IMAGEMEMXFER transfer;
        memset(&transfer, 0, sizeof(transfer));
        transfer.Compression = TWON_DONTCARE16;
        transfer.BytesPerRow = TWON_DONTCARE32;
        transfer.Columns = TWON_DONTCARE32;
        transfer.Rows = TWON_DONTCARE32;
        transfer.XOffset = TWON_DONTCARE32;
        transfer.YOffset = TWON_DONTCARE32;
        transfer.BytesWritten = TWON_DONTCARE32;
        transfer.Memory.Flags = TWMF_APPOWNS | TWMF_POINTER;
        transfer.Memory.Length = size;
        transfer.Memory.TheMem = (TW_MEMREF)buffer;

        rc = dsm_source(DG_IMAGE, DAT_IMAGEMEMXFER, MSG_GET, &transfer);
        if (rc == TWRC_SUCCESS || rc == TWRC_XFERDONE) {
            if (transfer.BytesWritten != TWON_DONTCARE32 && transfer.BytesWritten > 0 && transfer.BytesWritten <= size) {
                [pixels appendBytes:buffer length:transfer.BytesWritten];
            }
            if (bytesPerRow == 0 && transfer.BytesPerRow != TWON_DONTCARE32) bytesPerRow = transfer.BytesPerRow;
            if (columns == 0 && transfer.Columns != TWON_DONTCARE32) columns = transfer.Columns;
            if (transfer.Compression != TWON_DONTCARE16) compression = transfer.Compression;
        }
        if (rc != TWRC_SUCCESS) break;
    }
    free(buffer);
    *resultCode = rc;
    if (rc != TWRC_XFERDONE) return NULL;

    if (compression != TWCP_NONE) {
        /* Le pilote a envoyé un flux compressé (JPEG) : ImageIO le décode. */
        return image_from_encoded(pixels);
    }
    size_t width = columns > 0 ? columns : (info->ImageWidth > 0 ? (size_t)info->ImageWidth : 0);
    int bitsPerPixel = info->BitsPerPixel;
    if (bytesPerRow == 0 && width > 0 && bitsPerPixel > 0) {
        bytesPerRow = (TW_UINT32)((width * (size_t)bitsPerPixel + 7) / 8);
    }
    return image_from_raw(pixels, width, bytesPerRow, bitsPerPixel);
}

/* Transfert natif (mode de secours si le transfert mémoire n'est pas proposé par le pilote). */
static CGImageRef transfer_native(TW_UINT16 *resultCode) {
    TW_HANDLE handle = NULL;
    TW_UINT16 rc = dsm_source(DG_IMAGE, DAT_IMAGENATIVEXFER, MSG_GET, &handle);
    *resultCode = rc;
    if (rc != TWRC_XFERDONE || handle == NULL) return NULL;
    CGImageRef image = NULL;
    long size = handle_size(handle);
    void *p = handle_lock(handle);
    if (p != NULL && size > 0) {
        image = image_from_encoded([NSData dataWithBytes:p length:(NSUInteger)size]);
    }
    handle_unlock(handle);
    handle_free(handle);
    return image;
}

#pragma mark - Boucle de transfert

static void set_failure(NSString *code, NSString *message) {
    if (gFailCode != nil) return;
    gFailCode = code;
    gFailMessage = message;
}

static void set_failure_from_condition(TW_UINT16 cc, NSString *context) {
    switch (cc) {
        case TWCC_PAPERJAM:
            set_failure(@"paper_jam", @"Bourrage papier.");
            break;
        case TWCC_PAPERDOUBLEFEED:
            set_failure(@"double_feed", @"Double alimentation détectée.");
            break;
        case TWCC_NOMEDIA:
            set_failure(@"no_paper", @"Le chargeur est vide.");
            break;
        case TWCC_CHECKDEVICEONLINE:
            set_failure(@"offline", @"Le scanner ne répond pas.");
            break;
        default:
            set_failure(@"driver", [NSString stringWithFormat:@"Erreur du pilote pendant %@ : %@.", context, condition_name(cc)]);
            break;
    }
}

static void begin_transfers(void) {
    if (gTransferStarted || gFinished) return;
    gTransferStarted = YES;
    emit_status(@"Numérisation en cours…");
    /* Réglages réellement en vigueur au moment où le pilote livre la première image
       (après sa propre fenêtre de réglages, le cas échéant). */
    journal(@"Réglages en vigueur au début du transfert :");
    journal_current(CAP_DUPLEXENABLED);
    journal_current(ICAP_XRESOLUTION);
    journal_current(ICAP_PIXELTYPE);
    transfer_next();
}

/* Transfère une image, puis programme la suivante ou termine. */
static void transfer_next(void) {
    if (gFinished) return;
    BOOL more = NO;
    @autoreleasepool {
        TW_IMAGEINFO info;
        memset(&info, 0, sizeof(info));
        TW_UINT16 rc = dsm_source(DG_IMAGE, DAT_IMAGEINFO, MSG_GET, &info);
        if (rc != TWRC_SUCCESS) {
            set_failure_from_condition(source_condition(), @"la lecture des informations d'image");
        } else {
            TW_UINT16 transferResult = TWRC_FAILURE;
            CGImageRef image = (gXferMech == TWSX_MEMORY) ? transfer_memory(&info, &transferResult) : transfer_native(&transferResult);

            if (transferResult == TWRC_XFERDONE && image != NULL) {
                int dpi = (int)lround(fix32_to_double(info.XResolution));
                if (dpi <= 0) dpi = gOptDPI;
                gPageIndex += 1;
                NSString *name = [NSString stringWithFormat:@"%@%04d.tiff", gOptPrefix, gPageIndex];
                NSString *path = [gOptOutDir stringByAppendingPathComponent:name];
                if (write_tiff(image, path, dpi)) {
                    double yDPI = fix32_to_double(info.YResolution);
                    note_page_size(CGImageGetWidth(image), CGImageGetHeight(image), dpi, yDPI > 0 ? yDPI : dpi);
                    emit(@{ @"event": @"page", @"index": @(gPageIndex), @"path": path,
                            @"width": @(CGImageGetWidth(image)), @"height": @(CGImageGetHeight(image)), @"dpi": @(dpi) });
                } else {
                    gPageIndex -= 1;
                    set_failure(@"driver", [NSString stringWithFormat:@"Impossible d'écrire l'image « %@ ». Vérifiez l'espace disque.", path]);
                }
            } else if (transferResult == TWRC_CANCEL) {
                set_failure(@"cancelled", @"Numérisation annulée sur le scanner.");
            } else if (transferResult == TWRC_XFERDONE) {
                set_failure(@"driver", [NSString stringWithFormat:@"Le format d'image renvoyé par le pilote n'a pas pu être décodé (%d bits par pixel).", info.BitsPerPixel]);
            } else {
                set_failure_from_condition(source_condition(), @"le transfert de l'image");
            }
            if (image != NULL) CGImageRelease(image);
        }

        TW_PENDINGXFERS pending;
        memset(&pending, 0, sizeof(pending));
        TW_UINT16 endResult = dsm_source(DG_CONTROL, DAT_PENDINGXFERS, MSG_ENDXFER, &pending);
        more = (endResult == TWRC_SUCCESS && pending.Count != 0);
        BOOL stop = (gCancel != 0) || (gFailCode != nil) || (gOptCount > 0 && gPageIndex >= gOptCount);
        if (more && stop) {
            memset(&pending, 0, sizeof(pending));
            dsm_source(DG_CONTROL, DAT_PENDINGXFERS, MSG_RESET, &pending);
            more = NO;
        }
    }
    if (more) {
        /* On rend la main à la boucle d'événements entre deux pages. */
        dispatch_async(dispatch_get_main_queue(), ^{ transfer_next(); });
    } else {
        complete_scan();
    }
}

static void complete_scan(void) {
    if (gFinished) return;
    if (gCancel != 0 && gFailCode == nil) {
        set_failure(@"cancelled", @"Numérisation annulée.");
    }
    report_page_sizes();
    journal(@"Images reçues du pilote : %d%@", gPageIndex,
            gOptDuplex ? @" (recto verso demandé : deux images par feuille attendues)" : @" (recto seul demandé)");
    if (gFailCode != nil) {
        emit_error(gFailCode, gFailMessage ?: @"");
    }
    emit(@{ @"event": @"done", @"pages": @(gPageIndex) });
    finish(gFailCode == nil ? 0 : 5);
}

/* Appelé par le pilote lorsque des images sont prêtes ou qu'il demande la fermeture. */
static TW_UINT16 twain_callback(TW_IDENTITY *origin, TW_IDENTITY *destination, TW_UINT32 dg, TW_UINT16 dat, TW_UINT16 msg, TW_MEMREF data) {
    TW_UINT16 message = msg;
    if (msg == MSG_INVOKE_CALLBACK && data != NULL) {
        message = (TW_UINT16)((TW_CALLBACK *)data)->Message;
    }
    switch (message) {
        case MSG_XFERREADY:
            dispatch_async(dispatch_get_main_queue(), ^{ begin_transfers(); });
            break;
        case MSG_CLOSEDSREQ:
            dispatch_async(dispatch_get_main_queue(), ^{
                if (gTransferStarted) return;
                if (gOptShowUI) {
                    set_failure(@"cancelled", @"Fenêtre du pilote fermée sans numériser.");
                } else {
                    set_failure(@"driver", @"Le pilote a interrompu la numérisation avant la première page. Vérifiez que des feuilles sont placées dans le chargeur.");
                }
                complete_scan();
            });
            break;
        default:
            break;
    }
    return TWRC_SUCCESS;
}

#pragma mark - Commande « scan »

static TW_UINT16 paper_code(NSString *paper) {
    if ([paper isEqualToString:@"a4"]) return TWSS_A4;
    if ([paper isEqualToString:@"a5"]) return TWSS_A5;
    if ([paper isEqualToString:@"a6"]) return TWSS_A6;
    if ([paper isEqualToString:@"b5"]) return TWSS_JISB5;
    if ([paper isEqualToString:@"letter"]) return TWSS_USLETTER;
    if ([paper isEqualToString:@"legal"]) return TWSS_USLEGAL;
    if ([paper isEqualToString:@"card"]) return TWSS_BUSINESSCARD;
    return TWSS_A4;
}

/* Dimensions en millimètres du format fixe demandé (0 si détection automatique). */
static void paper_millimeters(NSString *paper, double *width, double *height) {
    *width = 0;
    *height = 0;
    if ([paper isEqualToString:@"a4"]) { *width = 210; *height = 297; }
    else if ([paper isEqualToString:@"a5"]) { *width = 148; *height = 210; }
    else if ([paper isEqualToString:@"a6"]) { *width = 105; *height = 148; }
    else if ([paper isEqualToString:@"b5"]) { *width = 182; *height = 257; }
    else if ([paper isEqualToString:@"letter"]) { *width = 215.9; *height = 279.4; }
    else if ([paper isEqualToString:@"legal"]) { *width = 215.9; *height = 355.6; }
    else if ([paper isEqualToString:@"card"]) { *width = 90; *height = 55; }
}

/* Nom du format standard dont la page a exactement les dimensions (à 2 pixels près), ou nil. */
static NSString *exact_standard_size(size_t width, size_t height, double xDPI, double yDPI) {
    struct { const char *name; double w; double h; } formats[] = {
        { "A4", 210, 297 }, { "US Letter", 215.9, 279.4 }, { "US Legal", 215.9, 355.6 },
    };
    for (size_t i = 0; i < sizeof(formats) / sizeof(formats[0]); i++) {
        double w = formats[i].w / 25.4 * xDPI;
        double h = formats[i].h / 25.4 * yDPI;
        if (fabs((double)width - w) <= 2.5 && fabs((double)height - h) <= 2.5) {
            return [NSString stringWithUTF8String:formats[i].name];
        }
    }
    return nil;
}

/* Compare chaque page reçue au format attendu, pour ne signaler que des écarts réellement constatés. */
static void note_page_size(size_t width, size_t height, double xDPI, double yDPI) {
    if (xDPI <= 0 || yDPI <= 0) return;
    double widthMM = (double)width / xDPI * 25.4;
    double heightMM = (double)height / yDPI * 25.4;
    if (gPageIndex == 1) {
        gFirstPageWidthMM = widthMM;
        gFirstPageHeightMM = heightMM;
    }
    NSString *standard = exact_standard_size(width, height, xDPI, yDPI);
    if (standard == nil) gAllPagesStandardSize = NO;
    else if (gStandardSizeName == nil) gStandardSizeName = standard;

    if (gExpectedWidthMM > 0 && gExpectedHeightMM > 0) {
        /* Tolérance de 6 % : le pilote peut rogner légèrement ou tourner la page. */
        BOOL upright = fabs(widthMM - gExpectedWidthMM) <= gExpectedWidthMM * 0.06 &&
                       fabs(heightMM - gExpectedHeightMM) <= gExpectedHeightMM * 0.06;
        BOOL turned = fabs(widthMM - gExpectedHeightMM) <= gExpectedHeightMM * 0.06 &&
                      fabs(heightMM - gExpectedWidthMM) <= gExpectedWidthMM * 0.06;
        if (!upright && !turned) gPagesOffExpectedSize += 1;
    }
}

/* Avertissements sur le format, établis d'après les pages réellement reçues. */
static void report_page_sizes(void) {
    if (gPageIndex <= 0 || gOptShowUI) return;
    journal(@"Première page reçue : %.0f × %.0f mm", gFirstPageWidthMM, gFirstPageHeightMM);
    if (gAutoPaperUnconfirmed && gAllPagesStandardSize && gStandardSizeName != nil) {
        emit_warning([NSString stringWithFormat:@"Le pilote n'a pas confirmé la détection automatique du format et les pages ont exactement le format %@. Si vos feuilles sont plus petites, choisissez leur format dans les réglages du scanner.", gStandardSizeName]);
    }
    if (gPagesOffExpectedSize > 0) {
        emit_warning([NSString stringWithFormat:@"Le pilote n'a pas appliqué le format de papier demandé (%.0f × %.0f mm) : les pages reçues mesurent %.0f × %.0f mm.",
                      gExpectedWidthMM, gExpectedHeightMM, gFirstPageWidthMM, gFirstPageHeightMM]);
    }
}

/* Avertissement sur un réglage. Sans objet lorsque la fenêtre du pilote est affichée :
   c'est alors l'utilisateur qui choisit les réglages dans cette fenêtre. */
static void warn_setting(NSString *message) {
    if (gOptShowUI) return;
    emit_warning(message);
}

static void configure_source(void) {
    double current = 0;

    journal(@"Demande : %d ppp, mode %@, recto verso %@, format %@, redressement %@%@",
            gOptDPI, gOptMode, gOptDuplex ? @"oui" : @"non", gOptPaper, gOptDeskew ? @"oui" : @"non",
            gOptShowUI ? @", fenêtre du pilote affichée" : @"");

    /* Pas de fenêtre de progression du pilote : l'application affiche la sienne. */
    apply_cap(CAP_INDICATORS, TWTY_BOOL, 0);

    /* Mode de transfert : mémoire de préférence, natif en secours. */
    if (cap_ok(apply_cap(ICAP_XFERMECH, TWTY_UINT16, TWSX_MEMORY))) {
        gXferMech = TWSX_MEMORY;
    } else if (cap_ok(apply_cap(ICAP_XFERMECH, TWTY_UINT16, TWSX_NATIVE))) {
        gXferMech = TWSX_NATIVE;
        emit_warning(@"Le pilote ne propose pas le transfert mémoire : transfert natif utilisé.");
    } else {
        gXferMech = TWSX_NATIVE;
    }

    /* Chargeur automatique. */
    if (!cap_ok(apply_cap(CAP_FEEDERENABLED, TWTY_BOOL, 1))) {
        warn_setting(@"Le pilote n'a pas confirmé l'activation du chargeur automatique.");
    }
    apply_cap(CAP_AUTOFEED, TWTY_BOOL, 1);

    /* Recto verso : demandé juste après l'activation du chargeur (ordre recommandé par la norme TWAIN),
       puis vérifié une dernière fois après tous les autres réglages. */
    journal_current(CAP_DUPLEX);

    /* Le pilote ne doit écarter aucune face : l'application détecte elle-même les pages blanches.
       Demandé avant le recto verso : dans les pilotes Canon, « ignorer les pages blanches » et « recto verso »
       sont deux valeurs d'un même réglage (face à numériser), et le recto verso doit avoir le dernier mot. */
    apply_cap(ICAP_AUTODISCARDBLANKPAGES, TWTY_INT32, TWBP_DISABLE);

    CapResult duplex = apply_cap(CAP_DUPLEXENABLED, TWTY_BOOL, gOptDuplex ? 1 : 0);

    /* Mode couleur. */
    int pixelType = TWPT_RGB;
    int bitDepth = 24;
    if ([gOptMode isEqualToString:@"gray"]) { pixelType = TWPT_GRAY; bitDepth = 8; }
    else if ([gOptMode isEqualToString:@"bw"]) { pixelType = TWPT_BW; bitDepth = 1; }
    if (!cap_ok(apply_cap(ICAP_PIXELTYPE, TWTY_UINT16, pixelType))) {
        warn_setting(@"Le pilote a refusé le mode de couleur demandé : son réglage par défaut est utilisé.");
    }
    apply_cap(ICAP_BITDEPTH, TWTY_UINT16, bitDepth);

    /* Résolution. */
    apply_cap(ICAP_UNITS, TWTY_UINT16, TWUN_INCHES);
    BOOL xOK = cap_ok(apply_cap(ICAP_XRESOLUTION, TWTY_FIX32, gOptDPI));
    BOOL yOK = cap_ok(apply_cap(ICAP_YRESOLUTION, TWTY_FIX32, gOptDPI));
    if (!xOK || !yOK) {
        warn_setting([NSString stringWithFormat:@"Le pilote a refusé la résolution de %d ppp : sa résolution par défaut est utilisée.", gOptDPI]);
    }

    /* Format du papier. */
    if ([gOptPaper isEqualToString:@"auto"]) {
        BOOL autoOK = cap_is(apply_cap(ICAP_AUTOSIZE, TWTY_UINT16, TWAS_AUTO), TWAS_AUTO);
        if (!autoOK) {
            autoOK = cap_is(apply_cap(ICAP_AUTOMATICBORDERDETECTION, TWTY_BOOL, 1), 1);
        }
        if (!autoOK) {
            /* Le pilote ne propose pas ces réglages par TWAIN. On ne force aucun format : il garde son propre
               réglage (les pilotes Canon détectent souvent le format d'eux-mêmes). Le résultat est vérifié
               sur les pages reçues, et un avertissement n'est émis que si elles ont un format fixe. */
            gAutoPaperUnconfirmed = YES;
            journal_current(ICAP_SUPPORTEDSIZES);
            journal_current(ICAP_UNDEFINEDIMAGESIZE);
        }
    } else {
        apply_cap(ICAP_AUTOSIZE, TWTY_UINT16, TWAS_NONE);
        apply_cap(ICAP_AUTOMATICBORDERDETECTION, TWTY_BOOL, 0);
        TW_UINT16 wanted = paper_code(gOptPaper);
        if (!cap_is(apply_cap(ICAP_SUPPORTEDSIZES, TWTY_UINT16, wanted), wanted)) {
            warn_setting(@"Le pilote a refusé le format de papier demandé : son format par défaut est utilisé.");
        } else {
            paper_millimeters(gOptPaper, &gExpectedWidthMM, &gExpectedHeightMM);
        }
    }

    /* Luminosité et contraste (-1000 à +1000). S'ils sont refusés, l'application les applique elle-même. */
    BOOL brightnessOK = cap_ok(apply_cap(ICAP_BRIGHTNESS, TWTY_FIX32, gOptBrightness));
    BOOL contrastOK = cap_ok(apply_cap(ICAP_CONTRAST, TWTY_FIX32, gOptContrast));
    emit(@{ @"event": @"applied", @"brightness": @(brightnessOK), @"contrast": @(contrastOK) });

    /* Redressement automatique. */
    if (!cap_ok(apply_cap(ICAP_AUTOMATICDESKEW, TWTY_BOOL, gOptDeskew ? 1 : 0)) && gOptDeskew) {
        warn_setting(@"Le redressement automatique n'est pas proposé par le pilote via TWAIN.");
    }

    /* Données non compressées. */
    apply_cap(ICAP_COMPRESSION, TWTY_UINT16, TWCP_NONE);

    if (get_cap_current(ICAP_PIXELFLAVOR, &current)) gPixelFlavor = (int)current;
    if (get_cap_current(ICAP_BITORDER, &current)) gBitOrder = (int)current;

    /* Recto verso : un autre réglage a pu le modifier, on le redemande si nécessaire. */
    double wantedDuplex = gOptDuplex ? 1 : 0;
    double duplexNow = 0;
    if (get_cap_current(CAP_DUPLEXENABLED, &duplexNow)) {
        if (fabs(duplexNow - wantedDuplex) > 0.01) {
            journal(@"CAP_DUPLEXENABLED vaut %g après les autres réglages : nouvelle demande.", duplexNow);
            duplex = apply_cap(CAP_DUPLEXENABLED, TWTY_BOOL, wantedDuplex);
        } else {
            duplex.hasCurrent = YES;
            duplex.current = duplexNow;
        }
    }
    if (gOptDuplex && !cap_is(duplex, 1)) {
        NSString *reason = cap_ok(duplex)
            ? @"le pilote a répondu favorablement mais laisse le recto verso désactivé"
            : [NSString stringWithFormat:@"réponse du pilote : %@", condition_name(duplex.cc)];
        warn_setting([NSString stringWithFormat:@"Le pilote du scanner n'a pas activé le recto verso (%@) : seul le recto sera numérisé. Vous pouvez activer « Fenêtre de réglages du pilote Canon » pour choisir le recto verso directement dans le pilote.", reason]);
    }

    /* Nombre d'images : -1 = tout le chargeur. */
    apply_cap(CAP_XFERCOUNT, TWTY_INT16, gOptCount > 0 ? gOptCount : -1);
}

static void run_scan(void) {
    if (gOptOutDir.length == 0) {
        emit_error(@"driver", @"Dossier de sortie manquant (--out).");
        finish(64);
    }
    [[NSFileManager defaultManager] createDirectoryAtPath:gOptOutDir withIntermediateDirectories:YES attributes:nil error:nil];

    if (!load_dsm()) {
        emit_error(@"no_dsm", @"TWAIN.framework est introuvable sur ce Mac.");
        finish(2);
    }
    emit_status(@"Connexion au pilote du scanner…");
    if (!open_dsm()) {
        emit_error(@"no_dsm", [NSString stringWithFormat:@"Impossible d'ouvrir le gestionnaire de sources TWAIN (%@).",
                               condition_name(manager_condition())]);
        finish(2);
    }
    if (!find_source(gOptSource ?: @"", &gSrc)) {
        emit_error(@"no_source", [NSString stringWithFormat:@"La source TWAIN « %@ » est introuvable. Le pilote du scanner est-il installé ?", gOptSource ?: @""]);
        finish(3);
    }
    TW_UINT16 rc = dsm_manager(DAT_IDENTITY, MSG_OPENDS, &gSrc);
    if (rc != TWRC_SUCCESS) {
        TW_UINT16 cc = manager_condition();
        emit_error(@"offline", [NSString stringWithFormat:@"Impossible d'ouvrir le scanner (%@). Vérifiez qu'il est allumé, bac ouvert, branché en USB, et qu'aucune autre application (CaptureOnTouch, par exemple) ne l'utilise.", condition_name(cc)]);
        finish(4);
    }
    gDSOpen = YES;

    /* Notification « images prêtes » par rappel. */
    TW_CALLBACK callback;
    memset(&callback, 0, sizeof(callback));
    callback.CallBackProc = (TW_MEMREF)twain_callback;
    callback.RefCon = NULL;
    callback.Message = 0;
    dsm_source(DG_CONTROL, DAT_CALLBACK, MSG_REGISTER_CALLBACK, &callback);

    emit_status(@"Réglage du scanner…");
    configure_source();

    /* Chargeur vide : inutile de lancer la numérisation.
       (Avec la fenêtre du pilote, les feuilles peuvent être placées après son ouverture.) */
    double paperDetectable = 0;
    double feederLoaded = 1;
    if (!gOptShowUI &&
        get_cap_current(CAP_PAPERDETECTABLE, &paperDetectable) && paperDetectable != 0 &&
        get_cap_current(CAP_FEEDERLOADED, &feederLoaded) && feederLoaded == 0) {
        emit_error(@"no_paper", @"Le chargeur est vide.");
        emit(@{ @"event": @"done", @"pages": @0 });
        finish(5);
    }

    TW_USERINTERFACE ui;
    memset(&ui, 0, sizeof(ui));
    ui.ShowUI = gOptShowUI ? 1 : 0;
    ui.ModalUI = 0;
    ui.hParent = NULL;
    if (gOptShowUI) {
        /* La fenêtre de réglages du pilote passe au premier plan ; la numérisation démarre depuis cette fenêtre. */
        emit_status(@"Fenêtre du pilote Canon ouverte : choisissez vos réglages puis lancez la numérisation depuis cette fenêtre.");
        [NSApp activateIgnoringOtherApps:YES];
    } else {
        emit_status(@"Démarrage de la numérisation…");
    }
    rc = dsm_source(DG_CONTROL, DAT_USERINTERFACE, MSG_ENABLEDS, &ui);
    journal(@"MSG_ENABLEDS (ShowUI=%d) : code %d", ui.ShowUI, rc);
    if (rc != TWRC_SUCCESS && rc != TWRC_CHECKSTATUS) {
        set_failure_from_condition(source_condition(), @"le démarrage de la numérisation");
        emit_error(gFailCode, gFailMessage);
        emit(@{ @"event": @"done", @"pages": @0 });
        finish(5);
    }
    gDSEnabled = YES;
    gEnableDate = [NSDate date];

    /* Surveillance : annulation, filet de sécurité si le rappel n'arrive pas, délai maximal. */
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(timer, ^{
        if (gFinished || gTransferStarted) return;
        if (gCancel != 0) {
            complete_scan();
            return;
        }
        NSTimeInterval elapsed = -[gEnableDate timeIntervalSinceNow];
        /* Fenêtre du pilote affichée : l'utilisateur prend le temps qu'il veut ; le pilote prévient par rappel. */
        if (gOptShowUI && elapsed < 3600) return;
        if (elapsed > 4) {
            /* Certains pilotes ne préviennent pas : on vérifie si une image est prête. */
            TW_IMAGEINFO info;
            memset(&info, 0, sizeof(info));
            if (dsm_source(DG_IMAGE, DAT_IMAGEINFO, MSG_GET, &info) == TWRC_SUCCESS) {
                begin_transfers();
                return;
            }
        }
        if (elapsed > 120) {
            set_failure(@"driver", @"Le scanner n'a envoyé aucune image dans le délai imparti. Vérifiez que des feuilles sont placées dans le chargeur.");
            complete_scan();
        }
    });
    dispatch_resume(timer);
    /* Le minuteur doit vivre jusqu'à la fin du processus. */
    gWatchdog = timer;
}

#pragma mark - Point d'entrée

static void on_signal(int signalNumber) {
    (void)signalNumber;
    gCancel = 1;
}

static NSString *argument_value(NSArray<NSString *> *arguments, NSUInteger *index) {
    if (*index + 1 >= arguments.count) return @"";
    *index += 1;
    return arguments[*index];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSMutableArray<NSString *> *arguments = [NSMutableArray array];
        for (int i = 1; i < argc; i++) {
            [arguments addObject:[NSString stringWithUTF8String:argv[i]] ?: @""];
        }
        NSString *command = arguments.count > 0 ? arguments[0] : @"";

        for (NSUInteger i = 1; i < arguments.count; i++) {
            NSString *option = arguments[i];
            if ([option isEqualToString:@"--source"]) gOptSource = argument_value(arguments, &i);
            else if ([option isEqualToString:@"--out"]) gOptOutDir = argument_value(arguments, &i);
            else if ([option isEqualToString:@"--prefix"]) gOptPrefix = argument_value(arguments, &i);
            else if ([option isEqualToString:@"--paper"]) gOptPaper = argument_value(arguments, &i);
            else if ([option isEqualToString:@"--mode"]) gOptMode = argument_value(arguments, &i);
            else if ([option isEqualToString:@"--dpi"]) gOptDPI = argument_value(arguments, &i).intValue;
            else if ([option isEqualToString:@"--duplex"]) gOptDuplex = argument_value(arguments, &i).intValue != 0;
            else if ([option isEqualToString:@"--brightness"]) gOptBrightness = argument_value(arguments, &i).intValue;
            else if ([option isEqualToString:@"--contrast"]) gOptContrast = argument_value(arguments, &i).intValue;
            else if ([option isEqualToString:@"--deskew"]) gOptDeskew = argument_value(arguments, &i).intValue != 0;
            else if ([option isEqualToString:@"--count"]) gOptCount = argument_value(arguments, &i).intValue;
            else if ([option isEqualToString:@"--ui"]) gOptShowUI = argument_value(arguments, &i).intValue != 0;
        }
        if (gOptDPI <= 0) gOptDPI = 300;
        if (gOptBrightness < -1000) gOptBrightness = -1000;
        if (gOptBrightness > 1000) gOptBrightness = 1000;
        if (gOptContrast < -1000) gOptContrast = -1000;
        if (gOptContrast > 1000) gOptContrast = 1000;

        BOOL isList = [command isEqualToString:@"list"];
        BOOL isDiagnose = [command isEqualToString:@"diagnose"];
        BOOL isScan = [command isEqualToString:@"scan"];
        if (!isList && !isDiagnose && !isScan) {
            fputs("Usage : TwainBridge list | diagnose [--source NOM] | scan --source NOM --out DOSSIER [options]\n", stderr);
            return 64;
        }

        signal(SIGINT, on_signal);
        signal(SIGTERM, on_signal);
        signal(SIGPIPE, SIG_IGN);

        /* Les pilotes TWAIN s'appuient sur Cocoa : il leur faut une application et une boucle d'événements. */
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (isList) run_list();
            else if (isDiagnose) run_diagnose();
            else run_scan();
        });
        [application run];
    }
    return 0;
}
