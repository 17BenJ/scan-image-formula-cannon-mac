/*
 * ScanDuoPanel — écoute le bouton « Start » du Canon imageFORMULA DR-C225 / DR-C225 II.
 *
 * Le pilote TWAIN ne signale pas à l'application l'appui sur le bouton du scanner. Ce petit programme
 * interroge donc directement le scanner en USB, avec la commande de lecture du panneau de commande
 * documentée par le projet libre SANE (pilote « canon_dr », qui prend en charge le DR-C225) :
 * commande READ (0x28) avec le type de données 0x84. Le scanner répond par 8 octets ;
 * le bit 7 du premier octet signale un appui sur « Start », le bit 6 un appui sur « Stop ».
 *
 * Il n'envoie que cette lecture, précédée à l'ouverture de TEST UNIT READY (le scanner est-il prêt ?),
 * et REQUEST SENSE lorsque le scanner signale une condition à acquitter (mise sous tension, sortie de
 * veille…), comme le fait SANE. Il ne lance jamais de numérisation lui-même et ne modifie aucun réglage.
 *
 * Le pilote Canon a besoin d'un accès exclusif au scanner : ScanDuo arrête ce programme avant chaque
 * numérisation et le relance ensuite. S'il perd son processus parent, il s'arrête de lui-même.
 *
 * Usage :
 *   ScanDuoPanel watch [--vendor 0x1083] [--product 0x1658] [--interval 100]
 *   ScanDuoPanel probe [--vendor 0x1083] [--product 0x1658]      (une seule lecture, pour le diagnostic)
 *
 * Sortie : un objet JSON par ligne sur la sortie standard.
 *   {"event":"handshake","attempts":1,"usb":"0x00000000","status":0,"sense":"inconnue"}   (probe seulement)
 *   {"event":"ready","raw":"0000000000000000"}
 *   {"event":"panel","start":1,"stop":0,"raw":"8000000000000000"}
 *   {"event":"button","name":"start"}
 *   {"event":"error","code":"not_found|busy|usb|protocol","message":"..."}
 *
 * Codes de sortie : 0 arrêt demandé, 3 scanner introuvable, 4 scanner occupé, 5 erreur USB, 6 réponse inattendue.
 */

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* Enveloppe USB des commandes des scanners Canon DR (voir SANE, canon_dr-cmd.h). */
#define USB_HEADER_LEN   12
#define USB_COMMAND_LEN  12
#define USB_STATUS_LEN   4
#define PANEL_LEN        8
#define SENSE_LEN        14

#define EXIT_NOT_FOUND   3
#define EXIT_BUSY        4
#define EXIT_USB         5
#define EXIT_PROTOCOL    6

typedef IOUSBInterfaceInterface190 **InterfaceRef;

typedef struct {
    InterfaceRef interface;
    UInt8 pipeIn;
    UInt8 pipeOut;
    UInt16 maxPacketIn;
} Scanner;

static volatile sig_atomic_t gStop = 0;

static void on_signal(int signalNumber) {
    (void)signalNumber;
    gStop = 1;
}

static void emit_error(const char *code, const char *message) {
    printf("{\"event\":\"error\",\"code\":\"%s\",\"message\":\"%s\"}\n", code, message);
    fflush(stdout);
}

static void hex(const uint8_t *bytes, size_t count, char *out) {
    static const char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < count; i++) {
        out[i * 2] = digits[bytes[i] >> 4];
        out[i * 2 + 1] = digits[bytes[i] & 0x0f];
    }
    out[count * 2] = '\0';
}

/* --- Recherche et ouverture du scanner ------------------------------------------------------ */

static io_service_t find_device(int vendor, int product) {
    const char *classes[] = { "IOUSBHostDevice", "IOUSBDevice" };
    for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++) {
        CFMutableDictionaryRef matching = IOServiceMatching(classes[i]);
        if (matching == NULL) continue;
        CFNumberRef vendorNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vendor);
        CFNumberRef productNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &product);
        CFDictionarySetValue(matching, CFSTR("idVendor"), vendorNumber);
        CFDictionarySetValue(matching, CFSTR("idProduct"), productNumber);
        CFRelease(vendorNumber);
        CFRelease(productNumber);
        /* IOServiceGetMatchingService consomme le dictionnaire. */
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, matching);
        if (service != 0) return service;
    }
    return 0;
}

static IOUSBDeviceInterface **device_interface(io_service_t service) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(service, kIOUSBDeviceUserClientTypeID,
                                                         kIOCFPlugInInterfaceID, &plugin, &score);
    if (kr != KERN_SUCCESS || plugin == NULL) return NULL;
    IOUSBDeviceInterface **device = NULL;
    (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&device);
    IODestroyPlugInInterface(plugin);
    return device;
}

/* Ouvre l'interface USB du scanner qui possède un canal d'émission et un canal de réception « bulk ».
   Renvoie 0 en cas de succès, sinon un code de sortie. */
static int open_interface(IOUSBDeviceInterface **device, Scanner *scanner, int *sawInterface) {
    IOUSBFindInterfaceRequest request;
    request.bInterfaceClass = kIOUSBFindInterfaceDontCare;
    request.bInterfaceSubClass = kIOUSBFindInterfaceDontCare;
    request.bInterfaceProtocol = kIOUSBFindInterfaceDontCare;
    request.bAlternateSetting = kIOUSBFindInterfaceDontCare;

    io_iterator_t iterator = 0;
    if ((*device)->CreateInterfaceIterator(device, &request, &iterator) != kIOReturnSuccess) return EXIT_USB;

    int result = EXIT_USB;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        *sawInterface = 1;
        IOCFPlugInInterface **plugin = NULL;
        SInt32 score = 0;
        kern_return_t kr = IOCreatePlugInInterfaceForService(service, kIOUSBInterfaceUserClientTypeID,
                                                             kIOCFPlugInInterfaceID, &plugin, &score);
        IOObjectRelease(service);
        if (kr != KERN_SUCCESS || plugin == NULL) continue;

        InterfaceRef interface = NULL;
        (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID190), (LPVOID *)&interface);
        IODestroyPlugInInterface(plugin);
        if (interface == NULL) continue;

        IOReturn opened = (*interface)->USBInterfaceOpen(interface);
        if (opened != kIOReturnSuccess) {
            (*interface)->Release(interface);
            /* Accès exclusif : un autre logiciel (pilote Canon, CaptureOnTouch…) utilise le scanner. */
            result = (opened == kIOReturnExclusiveAccess) ? EXIT_BUSY : EXIT_USB;
            continue;
        }

        UInt8 endpoints = 0;
        UInt8 pipeIn = 0, pipeOut = 0;
        UInt16 maxPacketIn = 0;
        (*interface)->GetNumEndpoints(interface, &endpoints);
        for (UInt8 pipe = 1; pipe <= endpoints; pipe++) {
            UInt8 direction = 0, number = 0, transferType = 0, interval = 0;
            UInt16 maxPacket = 0;
            if ((*interface)->GetPipeProperties(interface, pipe, &direction, &number, &transferType,
                                                &maxPacket, &interval) != kIOReturnSuccess) continue;
            if (transferType != kUSBBulk) continue;
            if (direction == kUSBIn && pipeIn == 0) { pipeIn = pipe; maxPacketIn = maxPacket; }
            if (direction == kUSBOut && pipeOut == 0) pipeOut = pipe;
        }
        if (pipeIn != 0 && pipeOut != 0) {
            scanner->interface = interface;
            scanner->pipeIn = pipeIn;
            scanner->pipeOut = pipeOut;
            scanner->maxPacketIn = maxPacketIn;
            result = 0;
            break;
        }
        (*interface)->USBInterfaceClose(interface);
        (*interface)->Release(interface);
    }
    IOObjectRelease(iterator);
    return result;
}

static int open_scanner(int vendor, int product, Scanner *scanner) {
    memset(scanner, 0, sizeof(*scanner));
    io_service_t service = find_device(vendor, product);
    if (service == 0) return EXIT_NOT_FOUND;

    IOUSBDeviceInterface **device = device_interface(service);
    IOObjectRelease(service);
    if (device == NULL) return EXIT_USB;

    int sawInterface = 0;
    int result = open_interface(device, scanner, &sawInterface);
    if (result != 0 && !sawInterface) {
        /* Aucune interface : le scanner n'est pas encore configuré. On active sa première configuration. */
        IOReturn opened = (*device)->USBDeviceOpen(device);
        if (opened == kIOReturnExclusiveAccess) {
            result = EXIT_BUSY;
        } else if (opened == kIOReturnSuccess) {
            IOUSBConfigurationDescriptorPtr configuration = NULL;
            if ((*device)->GetConfigurationDescriptorPtr(device, 0, &configuration) == kIOReturnSuccess &&
                configuration != NULL) {
                (*device)->SetConfiguration(device, configuration->bConfigurationValue);
            }
            (*device)->USBDeviceClose(device);
            result = open_interface(device, scanner, &sawInterface);
        }
    }
    (*device)->Release(device);
    return result;
}

static void close_scanner(Scanner *scanner) {
    if (scanner->interface == NULL) return;
    (*scanner->interface)->USBInterfaceClose(scanner->interface);
    (*scanner->interface)->Release(scanner->interface);
    scanner->interface = NULL;
}

/* --- Commandes ------------------------------------------------------------------------------ */

/* Envoie une commande et lit sa réponse puis son état, comme le fait SANE (do_usb_cmd).
   `status` reçoit l'octet d'état du scanner (0 = commande acceptée). */
static IOReturn run_command(Scanner *scanner, const uint8_t *cdb, size_t cdbLength,
                            uint8_t *response, size_t responseCapacity, size_t *responseLength, int *status) {
    InterfaceRef interface = scanner->interface;
    uint8_t buffer[1024];
    UInt32 readSize = scanner->maxPacketIn > 0 && scanner->maxPacketIn <= sizeof(buffer) ? scanner->maxPacketIn : 512;

    /* Étape « commande » : en-tête de 12 octets puis commande sur 12 octets. */
    uint8_t packet[USB_HEADER_LEN + USB_COMMAND_LEN];
    memset(packet, 0, sizeof(packet));
    UInt32 payload = (UInt32)sizeof(packet) - 4;
    packet[1] = (uint8_t)(payload >> 16);
    packet[2] = (uint8_t)(payload >> 8);
    packet[3] = (uint8_t)payload;
    packet[5] = 1;
    packet[6] = 0x90;
    memcpy(packet + USB_HEADER_LEN, cdb, cdbLength);
    IOReturn result = (*interface)->WritePipeTO(interface, scanner->pipeOut, packet, (UInt32)sizeof(packet), 1500, 3000);
    if (result != kIOReturnSuccess) return result;

    /* Étape « données », pour les commandes qui en renvoient. */
    UInt32 size = readSize;
    if (responseLength != NULL) *responseLength = 0;
    if (response != NULL && responseCapacity > 0) {
        result = (*interface)->ReadPipeTO(interface, scanner->pipeIn, buffer, &size, 1500, 3000);
        if (result != kIOReturnSuccess) return result;
        /* Certains modèles font précéder les données d'un en-tête de 12 octets (« padded read » dans SANE). */
        size_t offset = (size == responseCapacity + USB_HEADER_LEN) ? USB_HEADER_LEN : 0;
        size_t available = size - offset;
        size_t copied = available < responseCapacity ? available : responseCapacity;
        memcpy(response, buffer + offset, copied);
        if (responseLength != NULL) *responseLength = copied;
    }

    /* Étape « état » : 4 octets, le dernier est l'état de la commande. */
    size = readSize;
    result = (*interface)->ReadPipeTO(interface, scanner->pipeIn, buffer, &size, 1500, 3000);
    if (result != kIOReturnSuccess) return result;
    /* L'état est le dernier octet du paquet (4 octets, ou 16 avec l'en-tête des modèles « padded read »). */
    *status = (size >= USB_STATUS_LEN) ? buffer[size - 1] : -1;
    return kIOReturnSuccess;
}

static IOReturn read_panel(Scanner *scanner, uint8_t panel[PANEL_LEN], size_t *length, int *status) {
    uint8_t cdb[10];
    memset(cdb, 0, sizeof(cdb));
    cdb[0] = 0x28;       /* READ */
    cdb[2] = 0x84;       /* type de données : panneau de commande */
    cdb[8] = PANEL_LEN;  /* longueur demandée (octets 6 à 8) */
    return run_command(scanner, cdb, sizeof(cdb), panel, PANEL_LEN, length, status);
}

/* Dernière condition signalée par le scanner (clé, code et qualificatif), pour le diagnostic. */
static int gSenseKnown = 0;
static int gSenseKey = 0, gSenseCode = 0, gSenseQualifier = 0;

/* Acquitte une condition signalée par le scanner (mise sous tension, sortie de veille…). */
static IOReturn request_sense(Scanner *scanner) {
    uint8_t cdb[6];
    uint8_t sense[SENSE_LEN];
    size_t length = 0;
    int status = 0;
    memset(cdb, 0, sizeof(cdb));
    memset(sense, 0, sizeof(sense));
    cdb[0] = 0x03;       /* REQUEST SENSE */
    cdb[4] = SENSE_LEN;
    IOReturn result = run_command(scanner, cdb, sizeof(cdb), sense, sizeof(sense), &length, &status);
    if (result == kIOReturnSuccess && length >= SENSE_LEN) {
        gSenseKnown = 1;
        gSenseKey = sense[2] & 0x0f;
        gSenseCode = sense[12];
        gSenseQualifier = sense[13];
    }
    return result;
}

/* Demande au scanner s'il est prêt (commande sans données). */
static IOReturn test_unit_ready(Scanner *scanner, int *status) {
    uint8_t cdb[6];
    memset(cdb, 0, sizeof(cdb));   /* TEST UNIT READY = 0x00 */
    return run_command(scanner, cdb, sizeof(cdb), NULL, 0, NULL, status);
}

static void clear_pipes(Scanner *scanner) {
    (*scanner->interface)->ClearPipeStallBothEnds(scanner->interface, scanner->pipeIn);
    (*scanner->interface)->ClearPipeStallBothEnds(scanner->interface, scanner->pipeOut);
}

/* Après une commande refusée ou restée sans réponse : remet les canaux USB en état puis demande au
   scanner ce qui s'est passé, ce qui acquitte la condition (même séquence que SANE, do_usb_clear). */
static void recover(Scanner *scanner, int clearPipes) {
    usleep(100 * 1000);
    if (clearPipes) clear_pipes(scanner);
    if (request_sense(scanner) != kIOReturnSuccess) clear_pipes(scanner);
}

static void sense_text(char *out, size_t capacity) {
    if (gSenseKnown) snprintf(out, capacity, "%02x/%02x/%02x", gSenseKey, gSenseCode, gSenseQualifier);
    else snprintf(out, capacity, "inconnue");
}

/* --- Programme principal ------------------------------------------------------------------- */

static int parse_number(const char *text) {
    return (int)strtol(text, NULL, 0);
}

int main(int argc, const char *argv[]) {
    int vendor = 0x1083;
    int product = 0x1658;
    int intervalMS = 100;
    const char *command = argc > 1 ? argv[1] : "";
    int probe = strcmp(command, "probe") == 0;
    if (!probe && strcmp(command, "watch") != 0) {
        fputs("Usage : ScanDuoPanel watch|probe [--vendor ID] [--product ID] [--interval MS]\n", stderr);
        return 64;
    }
    for (int i = 2; i + 1 < argc; i += 2) {
        if (strcmp(argv[i], "--vendor") == 0) vendor = parse_number(argv[i + 1]);
        else if (strcmp(argv[i], "--product") == 0) product = parse_number(argv[i + 1]);
        else if (strcmp(argv[i], "--interval") == 0) intervalMS = parse_number(argv[i + 1]);
    }
    if (intervalMS < 50) intervalMS = 50;
    if (intervalMS > 2000) intervalMS = 2000;

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGPIPE, on_signal);

    Scanner scanner;
    int opened = open_scanner(vendor, product, &scanner);
    if (opened == EXIT_NOT_FOUND) {
        emit_error("not_found", "Scanner introuvable en USB.");
        return EXIT_NOT_FOUND;
    }
    if (opened == EXIT_BUSY) {
        emit_error("busy", "Le scanner est utilise par un autre logiciel.");
        return EXIT_BUSY;
    }
    if (opened != 0) {
        emit_error("usb", "Impossible d'ouvrir la liaison USB du scanner.");
        return EXIT_USB;
    }

    /* Comme SANE à l'ouverture : on vérifie que le scanner est prêt ; une demande d'état le sort de veille. */
    int attempts = 0;
    int ready = -1;
    IOReturn readyResult = kIOReturnSuccess;
    while (attempts < 4 && !gStop) {
        attempts += 1;
        ready = -1;
        readyResult = test_unit_ready(&scanner, &ready);
        if (readyResult == kIOReturnSuccess && ready == 0) break;
        if (readyResult == kIOReturnNoDevice || readyResult == kIOReturnNotAttached) break;
        recover(&scanner, readyResult != kIOReturnSuccess);
    }
    if (probe) {
        /* Détail utile au diagnostic : réponse du scanner à « es-tu prêt ? ». */
        char sense[24];
        sense_text(sense, sizeof(sense));
        printf("{\"event\":\"handshake\",\"attempts\":%d,\"usb\":\"0x%08x\",\"status\":%d,\"sense\":\"%s\"}\n",
               attempts, (unsigned)readyResult, ready, sense);
        fflush(stdout);
    }

    pid_t parent = getppid();
    int exitCode = 0;
    int usbFailures = 0;
    int refusals = 0;
    int announced = 0;
    int previousStart = 0;
    uint8_t previous[PANEL_LEN];
    memset(previous, 0, sizeof(previous));

    while (!gStop) {
        /* Processus parent disparu : on libère le scanner. */
        if (getppid() != parent) break;

        uint8_t panel[PANEL_LEN];
        size_t length = 0;
        int status = 0;
        memset(panel, 0, sizeof(panel));
        IOReturn result = read_panel(&scanner, panel, &length, &status);

        if (result == kIOReturnNoDevice || result == kIOReturnNotAttached) {
            emit_error("not_found", "Le scanner a ete debranche ou eteint.");
            exitCode = EXIT_NOT_FOUND;
            break;
        }
        if (result != kIOReturnSuccess) {
            /* Pas de réponse, ou canal bloqué par le scanner : il refuse la commande. */
            usbFailures += 1;
            recover(&scanner, 1);
            if (usbFailures >= 5 || (probe && usbFailures >= 3)) {
                char sense[24];
                char message[160];
                sense_text(sense, sizeof(sense));
                snprintf(message, sizeof(message),
                         "Erreur USB 0x%08x pendant la lecture du panneau (condition signalee par le scanner : %s).",
                         (unsigned)result, sense);
                emit_error("usb", message);
                exitCode = EXIT_USB;
                break;
            }
            usleep(300 * 1000);
            continue;
        }
        usbFailures = 0;

        if (status != 0 || length < 2) {
            /* Le scanner signale une condition : on l'acquitte puis on réessaie. */
            refusals += 1;
            if (status != 0) recover(&scanner, 0);
            if (refusals >= 20 || (probe && refusals >= 3)) {
                char sense[24];
                char message[160];
                sense_text(sense, sizeof(sense));
                snprintf(message, sizeof(message),
                         "Le scanner refuse la lecture du panneau (etat %d, %zu octets, condition : %s).",
                         status, length, sense);
                emit_error("protocol", message);
                exitCode = EXIT_PROTOCOL;
                break;
            }
            usleep(300 * 1000);
            continue;
        }
        refusals = 0;

        int start = (panel[0] >> 7) & 1;
        int stop = (panel[0] >> 6) & 1;
        char raw[PANEL_LEN * 2 + 1];
        hex(panel, PANEL_LEN, raw);

        if (!announced) {
            /* Première lecture : un appui antérieur au démarrage de l'écoute n'est pas pris en compte. */
            announced = 1;
            printf("{\"event\":\"ready\",\"raw\":\"%s\"}\n", raw);
            fflush(stdout);
            if (probe) break;
        } else {
            /* Seuls les deux premiers octets portent les boutons ; les suivants (compteur) ne sont pas signalés. */
            if (panel[0] != previous[0] || panel[1] != previous[1]) {
                printf("{\"event\":\"panel\",\"start\":%d,\"stop\":%d,\"raw\":\"%s\"}\n", start, stop, raw);
            }
            if (start && !previousStart) {
                printf("{\"event\":\"button\",\"name\":\"start\"}\n");
            }
            if (fflush(stdout) != 0) break;
        }
        previousStart = start;
        memcpy(previous, panel, sizeof(previous));

        usleep((useconds_t)intervalMS * 1000);
    }

    close_scanner(&scanner);
    return exitCode;
}
