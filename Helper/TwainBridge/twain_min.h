/*
 * twain_min.h — Définitions TWAIN minimales utilisées par TwainBridge.
 *
 * TWAIN est une norme ouverte (TWAIN Working Group). Ce fichier ne reprend que les types,
 * structures et constantes nécessaires au pont, avec la disposition mémoire utilisée par
 * la version macOS de TWAIN (alignement naturel « power », identifiant TW_IDENTITY.Id de la
 * taille d'un pointeur, poignées de type Handle, chaînes Pascal).
 */
#ifndef SCANDUO_TWAIN_MIN_H
#define SCANDUO_TWAIN_MIN_H

#if defined(__APPLE__)
#pragma options align = power
#endif

typedef char         **TW_HANDLE;
typedef char          *TW_MEMREF;

typedef unsigned char  TW_STR32[34];
typedef unsigned char  TW_STR255[256];

typedef char           TW_INT8;
typedef short          TW_INT16;
typedef int            TW_INT32;
typedef unsigned char  TW_UINT8;
typedef unsigned short TW_UINT16;
typedef unsigned int   TW_UINT32;
typedef unsigned short TW_BOOL;

typedef struct TW_FIX32 {
    TW_INT16  Whole;
    TW_UINT16 Frac;
} TW_FIX32;

typedef struct TW_FRAME {
    TW_FIX32 Left;
    TW_FIX32 Top;
    TW_FIX32 Right;
    TW_FIX32 Bottom;
} TW_FRAME;

typedef struct TW_MEMORY {
    TW_UINT32 Flags;
    TW_UINT32 Length;
    TW_MEMREF TheMem;
} TW_MEMORY;

typedef struct TW_VERSION {
    TW_UINT16 MajorNum;
    TW_UINT16 MinorNum;
    TW_UINT16 Language;
    TW_UINT16 Country;
    TW_STR32  Info;
} TW_VERSION;

typedef struct TW_ARRAY {
    TW_UINT16 ItemType;
    TW_UINT32 NumItems;
    TW_UINT8  ItemList[1];
} TW_ARRAY;

typedef struct TW_ENUMERATION {
    TW_UINT16 ItemType;
    TW_UINT32 NumItems;
    TW_UINT32 CurrentIndex;
    TW_UINT32 DefaultIndex;
    TW_UINT8  ItemList[1];
} TW_ENUMERATION;

typedef struct TW_ONEVALUE {
    TW_UINT16 ItemType;
    TW_UINT32 Item;
} TW_ONEVALUE;

typedef struct TW_RANGE {
    TW_UINT16 ItemType;
    TW_UINT32 MinValue;
    TW_UINT32 MaxValue;
    TW_UINT32 StepSize;
    TW_UINT32 DefaultValue;
    TW_UINT32 CurrentValue;
} TW_RANGE;

typedef struct TW_CAPABILITY {
    TW_UINT16 Cap;
    TW_UINT16 ConType;
    TW_HANDLE hContainer;
} TW_CAPABILITY;

typedef struct TW_IDENTITY {
    TW_MEMREF  Id;
    TW_VERSION Version;
    TW_UINT16  ProtocolMajor;
    TW_UINT16  ProtocolMinor;
    TW_UINT32  SupportedGroups;
    TW_STR32   Manufacturer;
    TW_STR32   ProductFamily;
    TW_STR32   ProductName;
} TW_IDENTITY;

typedef struct TW_IMAGEINFO {
    TW_FIX32  XResolution;
    TW_FIX32  YResolution;
    TW_INT32  ImageWidth;
    TW_INT32  ImageLength;
    TW_INT16  SamplesPerPixel;
    TW_INT16  BitsPerSample[8];
    TW_INT16  BitsPerPixel;
    TW_BOOL   Planar;
    TW_INT16  PixelType;
    TW_UINT16 Compression;
} TW_IMAGEINFO;

typedef struct TW_IMAGEMEMXFER {
    TW_UINT16 Compression;
    TW_UINT32 BytesPerRow;
    TW_UINT32 Columns;
    TW_UINT32 Rows;
    TW_UINT32 XOffset;
    TW_UINT32 YOffset;
    TW_UINT32 BytesWritten;
    TW_MEMORY Memory;
} TW_IMAGEMEMXFER;

typedef struct TW_PENDINGXFERS {
    TW_UINT16 Count;
    union {
        TW_UINT32 EOJ;
        TW_UINT32 Reserved;
    } TW_JOBCONTROL;
} TW_PENDINGXFERS;

typedef struct TW_SETUPMEMXFER {
    TW_UINT32 MinBufSize;
    TW_UINT32 MaxBufSize;
    TW_UINT32 Preferred;
} TW_SETUPMEMXFER;

typedef struct TW_STATUS {
    TW_UINT16 ConditionCode;
    TW_UINT16 Reserved;
} TW_STATUS;

typedef struct TW_USERINTERFACE {
    TW_BOOL   ShowUI;
    TW_BOOL   ModalUI;
    TW_HANDLE hParent;
} TW_USERINTERFACE;

typedef struct TW_CALLBACK {
    TW_MEMREF CallBackProc;
    TW_MEMREF RefCon;
    TW_INT16  Message;
} TW_CALLBACK;

#if defined(__APPLE__)
#pragma options align = reset
#endif

/* Point d'entrée du gestionnaire de sources (TWAIN.framework). */
typedef TW_UINT16 (*DSMENTRYPROC)(TW_IDENTITY *pOrigin, TW_IDENTITY *pDest,
                                  TW_UINT32 DG, TW_UINT16 DAT, TW_UINT16 MSG, TW_MEMREF pData);

/* Version du protocole. */
#define TWON_PROTOCOLMAJOR 1
#define TWON_PROTOCOLMINOR 9

/* Conteneurs. */
#define TWON_ARRAY        3
#define TWON_ENUMERATION  4
#define TWON_ONEVALUE     5
#define TWON_RANGE        6
#define TWON_DONTCARE16   0xffff
#define TWON_DONTCARE32   0xffffffff

/* Drapeaux mémoire. */
#define TWMF_APPOWNS  0x1
#define TWMF_POINTER  0x8

/* Types d'éléments. */
#define TWTY_INT8    0x0000
#define TWTY_INT16   0x0001
#define TWTY_INT32   0x0002
#define TWTY_UINT8   0x0003
#define TWTY_UINT16  0x0004
#define TWTY_UINT32  0x0005
#define TWTY_BOOL    0x0006
#define TWTY_FIX32   0x0007
#define TWTY_FRAME   0x0008
#define TWTY_STR32   0x0009
#define TWTY_STR64   0x000a
#define TWTY_STR128  0x000b
#define TWTY_STR255  0x000c

/* Groupes de données. */
#define DG_CONTROL 0x0001
#define DG_IMAGE   0x0002

/* Types d'arguments. */
#define DAT_NULL            0x0000
#define DAT_CAPABILITY      0x0001
#define DAT_IDENTITY        0x0003
#define DAT_PARENT          0x0004
#define DAT_PENDINGXFERS    0x0005
#define DAT_SETUPMEMXFER    0x0006
#define DAT_STATUS          0x0008
#define DAT_USERINTERFACE   0x0009
#define DAT_CALLBACK        0x0010
#define DAT_IMAGEINFO       0x0101
#define DAT_IMAGEMEMXFER    0x0103
#define DAT_IMAGENATIVEXFER 0x0104

/* Messages. */
#define MSG_GET               0x0001
#define MSG_GETCURRENT        0x0002
#define MSG_GETDEFAULT        0x0003
#define MSG_GETFIRST          0x0004
#define MSG_GETNEXT           0x0005
#define MSG_SET               0x0006
#define MSG_RESET             0x0007
#define MSG_XFERREADY         0x0101
#define MSG_CLOSEDSREQ        0x0102
#define MSG_CLOSEDSOK         0x0103
#define MSG_DEVICEEVENT       0x0104
#define MSG_OPENDSM           0x0301
#define MSG_CLOSEDSM          0x0302
#define MSG_OPENDS            0x0401
#define MSG_CLOSEDS           0x0402
#define MSG_DISABLEDS         0x0501
#define MSG_ENABLEDS          0x0502
#define MSG_ENDXFER           0x0701
#define MSG_REGISTER_CALLBACK 0x0902
#define MSG_INVOKE_CALLBACK   0x0903

/* Capacités. */
#define CAP_XFERCOUNT                 0x0001
#define ICAP_COMPRESSION              0x0100
#define ICAP_PIXELTYPE                0x0101
#define ICAP_UNITS                    0x0102
#define ICAP_XFERMECH                 0x0103
#define CAP_FEEDERENABLED             0x1002
#define CAP_FEEDERLOADED              0x1003
#define CAP_SUPPORTEDCAPS             0x1005
#define CAP_AUTOFEED                  0x1007
#define CAP_INDICATORS                0x100b
#define CAP_PAPERDETECTABLE           0x100d
#define CAP_UICONTROLLABLE            0x100e
#define CAP_DEVICEONLINE              0x100f
#define CAP_AUTOSCAN                  0x1010
#define CAP_DUPLEX                    0x1012
#define CAP_DUPLEXENABLED             0x1013
#define ICAP_AUTOBRIGHT               0x1100
#define ICAP_BRIGHTNESS               0x1101
#define ICAP_CONTRAST                 0x1103
#define ICAP_ORIENTATION              0x1110
#define ICAP_PHYSICALWIDTH            0x1111
#define ICAP_PHYSICALHEIGHT           0x1112
#define ICAP_FRAMES                   0x1114
#define ICAP_XRESOLUTION              0x1118
#define ICAP_YRESOLUTION              0x1119
#define ICAP_BITORDER                 0x111c
#define ICAP_PIXELFLAVOR              0x111f
#define ICAP_PLANARCHUNKY             0x1120
#define ICAP_ROTATION                 0x1121
#define ICAP_SUPPORTEDSIZES           0x1122
#define ICAP_THRESHOLD                0x1123
#define ICAP_BITDEPTH                 0x112b
#define ICAP_UNDEFINEDIMAGESIZE       0x112d
#define ICAP_AUTODISCARDBLANKPAGES    0x1134
#define ICAP_AUTOMATICBORDERDETECTION 0x1150
#define ICAP_AUTOMATICDESKEW          0x1151
#define ICAP_AUTOMATICROTATE          0x1152
#define ICAP_AUTOSIZE                 0x1156

/* Valeurs de capacités. */
#define TWCP_NONE       0
#define TWPT_BW         0
#define TWPT_GRAY       1
#define TWPT_RGB        2
#define TWUN_INCHES     0
#define TWSX_NATIVE     0
#define TWSX_FILE       1
#define TWSX_MEMORY     2
#define TWPF_CHOCOLATE  0
#define TWPF_VANILLA    1
#define TWBO_LSBFIRST   0
#define TWBO_MSBFIRST   1
#define TWAS_NONE       0
#define TWAS_AUTO       1

/* ICAP_AUTODISCARDBLANKPAGES */
#define TWBP_DISABLE    (-2)
#define TWBP_AUTO       (-1)

/* CAP_DUPLEX */
#define TWDX_NONE         0
#define TWDX_1PASSDUPLEX  1
#define TWDX_2PASSDUPLEX  2

#define TWSS_NONE          0
#define TWSS_A4            1
#define TWSS_JISB5         2
#define TWSS_USLETTER      3
#define TWSS_USLEGAL       4
#define TWSS_A5            5
#define TWSS_A6            13
#define TWSS_BUSINESSCARD  53

/* Langue et pays. */
#define TWLG_FRENCH  5
#define TWCY_FRANCE  33

/* Codes de retour. */
#define TWRC_SUCCESS      0
#define TWRC_FAILURE      1
#define TWRC_CHECKSTATUS  2
#define TWRC_CANCEL       3
#define TWRC_XFERDONE     6
#define TWRC_ENDOFLIST    7

/* Codes de condition. */
#define TWCC_SUCCESS            0
#define TWCC_BUMMER             1
#define TWCC_LOWMEMORY          2
#define TWCC_NODS               3
#define TWCC_MAXCONNECTIONS     4
#define TWCC_OPERATIONERROR     5
#define TWCC_BADCAP             6
#define TWCC_BADPROTOCOL        9
#define TWCC_BADVALUE           10
#define TWCC_SEQERROR           11
#define TWCC_BADDEST            12
#define TWCC_CAPUNSUPPORTED     13
#define TWCC_CAPBADOPERATION    14
#define TWCC_CAPSEQERROR        15
#define TWCC_DENIED             16
#define TWCC_PAPERJAM           20
#define TWCC_PAPERDOUBLEFEED    21
#define TWCC_FILEWRITEERROR     22
#define TWCC_CHECKDEVICEONLINE  23
#define TWCC_INTERLOCK          24
#define TWCC_DAMAGEDCORNER      25
#define TWCC_FOCUSERROR         26
#define TWCC_DOCTOOLIGHT        27
#define TWCC_DOCTOODARK         28
#define TWCC_NOMEDIA            29

#endif /* SCANDUO_TWAIN_MIN_H */
