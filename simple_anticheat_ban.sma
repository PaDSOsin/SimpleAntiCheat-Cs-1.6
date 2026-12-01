/*
 * Simple AntiCheat: Fingerprint Ban \ Simple AntiCheat: Бан по отпечатку
 *
 * Sub-plugin of Simple AntiCheat (AMX Mod X 1.8.2+, Counter-Strike 1.6). \ Саб-плагин Simple AntiCheat (AMX Mod X 1.8.2+, Counter-Strike 1.6).
 *
 * What it does \ Что делает:
 *   - Takes the punishments of the anticheat over and turns them into bans (acb_mode). \ Перехватывает наказания античита и превращает их в баны.
 *   - Collects everything the server can learn about a player: \ Собирает всё, что сервер может узнать об игроке:
 *       - IP, nick, SteamID \ IP, ник, SteamID;
 *       - setinfo values (password = sv_password, _pw, *sid, model, lang...) \ значения setinfo (password = sv_password, _pw, *sid, model, lang...);
 *       - client "PC" values: mouse, video, sound, network, HUD cvars (asked with cvar queries). \ "значения ПК" клиента: квары мыши, видео, звука, сети, HUD (запрашиваются через cvar query).
 *   - Builds a unique fingerprint (hash of all PC values) and keeps every value separately for a similarity check. \ Строит уникальный отпечаток (хэш всех значений ПК) и хранит каждое значение отдельно для проверки на похожесть.
 *   - A player that matches a ban by ANY identifier is banned: \ Игрок, совпавший с баном по ЛЮБОМУ идентификатору, получает бан:
 *       SteamID, nick, a "match" setinfo value, the full fingerprint hash or a fingerprint that is acb_pc_percent % equal. \ SteamID, ник, setinfo-значение типа "match", полный хэш отпечатка или отпечаток, совпадающий на acb_pc_percent %.
 *     IP alone never bans (one IP can be shared by many people), it is only logged / shown to admins, or lowers the fingerprint threshold (acb_ip_mode 2). \ Один только IP никогда не банит (один IP бывает у многих людей): он только пишется в лог / показывается админам или снижает порог похожести отпечатка (acb_ip_mode 2).
 *   - Ban evasion: the new identifiers of a player caught by a match are saved as a linked ban (acb_chain), so changing one more thing later does not help. \ Обход бана: новые данные пойманного игрока сохраняются как связанный бан (acb_chain), поэтому смена ещё чего-нибудь потом не поможет.
 *
 * Privacy \ Приватность:
 *   "match" setinfo values (passwords!) are never stored or logged as plain text, only their hash. \ Значения setinfo типа "match" (пароли!) не хранятся и не пишутся в лог открытым текстом, только их хэш.
 *
 * Commands \ Команды:
 *   amx_acban <name|#userid> [minutes] [reason] - fingerprint ban \ бан по отпечатку
 *   amx_acunban <ban id>                        - remove a ban \ снять бан
 *   amx_acbanlist [page]                        - list of bans \ список банов
 *   amx_acbaninfo <ban id>                      - all data of a ban \ все данные бана
 *   amx_acfp <name|#userid>                     - collected fingerprint of a player \ собранный отпечаток
 *   amx_acbanreload                             - reload lists and bans \ перечитать списки и баны
 *
 * Files \ Файлы:
 *   configs/simple_anticheat_ban.cfg   - cvars \ квары
 *   configs/simple_anticheat_ban.ini   - setinfo keys, PC cvars, ignore lists \ ключи setinfo, квары ПК, исключения
 *   data/simple_anticheat_bans.txt     - ban database \ база банов
 *   data/lang/simple_anticheat_ban.txt - chat messages (en / ru) \ сообщения в чат (en / ru)
 *   logs/anticheat_ban.log             - bans and matches \ баны и совпадения
 *
 * 1.0.1 \ 1.0.1:
 *   - The similarity search reads only the PC parts, the expiry and the IP of a ban \ Поиск похожих отпечатков читает только части ПК, срок и IP бана
 *     (separate arrays) instead of copying the whole ban record for every ban. \ (отдельные массивы), а не копирует целую запись для каждого бана.
 *   - Ban ids are never reused: after an unban or the cleanup of expired bans \ ID банов больше не используются повторно: после разбана или очистки истёкших
 *     the next id is kept in the ban file ("#next N"), so linked bans (parent #id) \ банов следующий ID хранится в файле ("#next N"), поэтому связанные баны (parent #id)
 *     can no longer point to a new, unrelated ban. \ больше не могут указывать на новый, посторонний бан.
 */
 
#include <amxmodx>
#include <amxmisc>
#include <cellarray>
#include <celltrie>
#pragma dynamic 32768
#define PLUGIN  "Simple AntiCheat: Fingerprint Ban"
#define VERSION "1.0.1"
#define AUTHOR  "Rust"
#define MAXP            33
#define TASK_QUERY      6100
#define TASK_QTIMEOUT   6200
#define TASK_BAN        6300
#define CFG_FILE        "simple_anticheat_ban.cfg"
#define LIST_FILE       "simple_anticheat_ban.ini"
#define BAN_FILE        "simple_anticheat_bans.txt"
#define LOG_FILE        "anticheat_ban.log"
#define DICT_FILE       "simple_anticheat_ban.txt"
#define MAX_COMP        80
#define MAX_MATCH       16
#define VAL_LEN         48
#define LINE_LEN        8192
#define HASH_LEN        17
#define SEP_FIELD       9
#define SEP_ITEM        31
#define SEP_KV          30
#define V_BAD           "#bad"
#define V_PRIV          "#priv"
#define DEF_KICK_MSG    "You are banned (ban #[id], [time]). Reason: [reason]. [contact]"
enum _:BanRec
{
    br_Id,
    br_Created,
    br_Expire,
    br_Parent,
    br_Admin[32],
    br_Name[32],
    br_Auth[35],
    br_Ip[16],
    br_Reason[96],
    br_Hash[HASH_LEN],
    br_Match[512],
    br_Comp[MAX_COMP]
};
new g_szComp[MAX_COMP][32];
new bool:g_bCompInfo[MAX_COMP];
new g_szCompKey[MAX_COMP][32];
new g_iCompCount;
new g_iCvarComps;
new g_szMatchKey[MAX_MATCH][32];
new g_iMatchCount;
new Trie:g_tCompIdx;
new Trie:g_tCommon;
new Trie:g_tIgnoreName;
new Trie:g_tIgnoreValue;
new Array:g_aBans;
new Array:g_aBanExpiry;
new Array:g_aBanComp;
new Array:g_aBanIp;
new Trie:g_tIndex;
new g_iNextId = 1;
new g_Rec[BanRec];
new g_szLine[LINE_LEN];
new g_szLine2[LINE_LEN];
new g_szDataDir[128];
new g_pcEnable, g_pcMode, g_pcBanTime, g_pcBanWait, g_pcImmunity;
new g_pcNotify, g_pcAdminNotify;
new g_pcMatchAuth, g_pcMatchName, g_pcNameMin, g_pcMatchSetinfo;
new g_pcMatchHash, g_pcMatchSimilar, g_pcPcPercent, g_pcPcMin, g_pcPcRare;
new g_pcIpMode, g_pcPcPercentIp, g_pcChain, g_pcChainWait;
new g_pcQueryStart, g_pcQueryBatch, g_pcQueryDelay, g_pcQueryTimeout;
new g_pcKickMsg, g_pcContact;
new g_pSvPassword;
new bool:g_bIgnore[MAXP];
new bool:g_bInfo[MAXP];
new g_szName[MAXP][32];
new g_szAuth[MAXP][35];
new g_szIp[MAXP][16];
new g_szMatchRaw[MAXP][MAX_MATCH][64];
new g_szCompVal[MAXP][MAX_COMP][VAL_LEN];
new g_iCompHash[MAXP][MAX_COMP];
new bool:g_bCompRare[MAXP][MAX_COMP];
new g_iQueryPos[MAXP];
new g_iQuerySerial[MAXP];
new g_iAnswers[MAXP];
new bool:g_bPcStarted[MAXP];
new bool:g_bPcDone[MAXP];
new g_szFpHash[MAXP][HASH_LEN];
new g_iRareOwn[MAXP];
new g_iMatchId[MAXP];
new g_iIpBanId[MAXP];
new bool:g_bEnforced[MAXP];
new bool:g_bPending[MAXP];
new g_iPendExpire[MAXP];
new g_iPendParent[MAXP];
new g_iPendShow[MAXP];
new g_szPendReason[MAXP][96];
new g_szPendAdmin[MAXP][32];
new const g_szDefMatch[][] = { "password", "_pw", "*sid" };
new const g_szDefComp[][] =
{
    "sensitivity", "m_yaw", "m_pitch", "m_filter", "m_rawinput", "zoom_sensitivity_ratio",
    "fps_max", "gamma", "brightness", "gl_vsync", "volume", "bgmvolume", "MP3Volume",
    "rate", "cl_cmdrate", "cl_updaterate", "ex_interp", "cl_dlmax",
    "cl_crosshair_color", "cl_crosshair_size", "cl_dynamiccrosshair", "hud_fastswitch",
    "cl_logocolor", "cl_logofile", "con_color", "@model", "@_vgui_menus", "@lang"
};
public plugin_natives()
{
    register_library("simple_anticheat_ban");
    register_native("sac_fp_ban", "native_fp_ban");
    register_native("sac_fp_get_match", "native_fp_get_match");
}
public plugin_init()
{
    register_plugin(PLUGIN, VERSION, AUTHOR);
    register_cvar("simple_acb_version", VERSION, FCVAR_SERVER | FCVAR_SPONLY);
    set_cvar_string("simple_acb_version", VERSION);
    register_dictionary(DICT_FILE);
    g_pcEnable        = register_cvar("acb_enable",          "1");
    g_pcMode          = register_cvar("acb_mode",            "1");
    g_pcBanTime       = register_cvar("acb_ban_time",        "0");
    g_pcBanWait       = register_cvar("acb_ban_wait",        "2.0");
    g_pcImmunity      = register_cvar("acb_immunity",        "0");
    g_pcNotify        = register_cvar("acb_notify",          "1");
    g_pcAdminNotify   = register_cvar("acb_admin_notify",    "1");
    g_pcMatchAuth     = register_cvar("acb_match_auth",      "1");
    g_pcMatchName     = register_cvar("acb_match_name",      "1");
    g_pcNameMin       = register_cvar("acb_name_min",        "3");
    g_pcMatchSetinfo  = register_cvar("acb_match_setinfo",   "1");
    g_pcMatchHash     = register_cvar("acb_match_hash",      "1");
    g_pcMatchSimilar  = register_cvar("acb_match_similar",   "1");
    g_pcPcPercent     = register_cvar("acb_pc_percent",      "90");
    g_pcPcMin         = register_cvar("acb_pc_min",          "20");
    g_pcPcRare        = register_cvar("acb_pc_rare",         "6");
    g_pcIpMode        = register_cvar("acb_ip_mode",         "1");
    g_pcPcPercentIp   = register_cvar("acb_pc_percent_ip",   "75");
    g_pcChain         = register_cvar("acb_chain",           "1");
    g_pcChainWait     = register_cvar("acb_chain_wait",      "15.0");
    g_pcQueryStart    = register_cvar("acb_query_start",     "3.0");
    g_pcQueryBatch    = register_cvar("acb_query_batch",     "3");
    g_pcQueryDelay    = register_cvar("acb_query_delay",     "0.3");
    g_pcQueryTimeout  = register_cvar("acb_query_timeout",   "12.0");
    g_pcKickMsg       = register_cvar("acb_kick_msg",        DEF_KICK_MSG);
    g_pcContact       = register_cvar("acb_contact",         "");
    register_concmd("amx_acban",       "cmd_Ban",     ADMIN_BAN,  "<name|#userid> [minutes] [reason] - fingerprint ban");
    register_concmd("amx_acunban",     "cmd_Unban",   ADMIN_BAN,  "<ban id> - remove a fingerprint ban");
    register_concmd("amx_acbanlist",   "cmd_List",    ADMIN_BAN,  "[page] - list of fingerprint bans");
    register_concmd("amx_acbaninfo",   "cmd_Info",    ADMIN_BAN,  "<ban id> - all data of a ban");
    register_concmd("amx_acfp",        "cmd_Fp",      ADMIN_BAN,  "<name|#userid> - collected fingerprint of a player");
    register_concmd("amx_acbanreload", "cmd_Reload",  ADMIN_RCON, "- reload lists and bans");
    g_tCompIdx     = TrieCreate();
    g_tCommon      = TrieCreate();
    g_tIgnoreName  = TrieCreate();
    g_tIgnoreValue = TrieCreate();
    g_tIndex       = TrieCreate();
    g_aBans        = ArrayCreate(BanRec, 64);
    g_aBanExpiry   = ArrayCreate(1, 64);
    g_aBanComp     = ArrayCreate(MAX_COMP, 64);
    g_aBanIp       = ArrayCreate(16, 64);
    get_localinfo("amxx_datadir", g_szDataDir, charsmax(g_szDataDir));
    if (!g_szDataDir[0])
        copy(g_szDataDir, charsmax(g_szDataDir), "addons/amxmodx/data");
}
public plugin_cfg()
{
    new dir[128], path[192];
    get_configsdir(dir, charsmax(dir));
    formatex(path, charsmax(path), "%s/%s", dir, CFG_FILE);
    if (file_exists(path))
    {
        server_cmd("exec ^"%s^"", path);
        server_exec();
    }
    g_pSvPassword = get_cvar_pointer("sv_password");
    LoadLists();
    if (LoadBans() > 0)
    {
        RewriteBans(0);
        LoadBans();
    }
    if (!LibraryExists("simple_anticheat", LibType_Library))
        log_amx("[ACB] simple_anticheat.amxx (1.5.2+) is not loaded: only matches and manual bans work / античит не загружен: работают только совпадения и ручные баны");
}
public plugin_end()
{
    for (new id = 1; id < MAXP; id++)
    {
        if (g_bPending[id])
            FinalizeBan(id, false);
    }
}
CleanStr(str[])
{
    for (new i = 0; str[i]; i++)
    {
        if (str[i] > 0 && str[i] < ' ')
            str[i] = ' ';
    }
}
SafeMsg(str[])
{
    for (new i = 0; str[i]; i++)
    {
        if (str[i] == '"' || str[i] == ';' || str[i] == 39 || (str[i] > 0 && str[i] < ' '))
            str[i] = ' ';
    }
}
bool:IsNumStr(const s[])
{
    new i = 0, digits = 0, dots = 0;
    if (s[0] == '-' || s[0] == '+')
        i = 1;
    for (; s[i]; i++)
    {
        if (s[i] >= '0' && s[i] <= '9')
            digits++;
        else if (s[i] == '.')
        {
            if (++dots > 1)
                return false;
        }
        else
            return false;
    }
    return (digits > 0);
}
NormNum(s[], len)
{
    new Float:f = str_to_float(s);
    formatex(s, len, "%.4f", f);
    new l = strlen(s);
    if (contain(s, ".") != -1)
    {
        while (l > 1 && s[l - 1] == '0')
            s[--l] = 0;
        if (l > 0 && s[l - 1] == '.')
            s[--l] = 0;
    }
    if (equal(s, "-0"))
        copy(s, len, "0");
}
NormValue(const src[], out[], len)
{
    copy(out, len, src);
    CleanStr(out);
    trim(out);
    strtolower(out);
    if (IsNumStr(out))
        NormNum(out, len);
}
NormName(const src[], out[], len)
{
    new tmp[64];
    copy(tmp, charsmax(tmp), src);
    CleanStr(tmp);
    trim(tmp);
    if (tmp[0] == '(')
    {
        new i = 1;
        while (tmp[i] >= '0' && tmp[i] <= '9')
            i++;
        if (i > 1 && tmp[i] == ')')
        {
            copy(out, len, tmp[i + 1]);
            copy(tmp, charsmax(tmp), out);
            trim(tmp);
        }
    }
    copy(out, len, tmp);
    strtolower(out);
}
FnvStr(const s[], h)
{
    for (new i = 0; s[i]; i++)
    {
        h ^= (s[i] & 0xFF);
        h *= 16777619;
    }
    return h;
}
FnvChar(c, h)
{
    h ^= (c & 0xFF);
    h *= 16777619;
    return h;
}
ValHash(const v[])
{
    new h = FnvStr(v, -2128831035);
    return h ? h : 1;
}
Hex32(v, out[], pos)
{
    new const hex[] = "0123456789abcdef";
    for (new i = 7; i >= 0; i--)
    {
        out[pos + i] = hex[v & 15];
        v = v >>> 4;
    }
    out[pos + 8] = 0;
}
Hash64(const s[], out[])
{
    Hex32(FnvStr(s, -2128831035), out, 0);
    Hex32(FnvStr(s, 19088743), out, 8);
}
AddStr(buf[], &len, max, const s[])
{
    if (len < max)
        len += copy(buf[len], max - len, s);
}
AddChar(buf[], &len, max, c)
{
    if (len < max)
    {
        buf[len++] = c;
        buf[len] = 0;
    }
}
GetField(const src[], n, sep, out[], len)
{
    new i = 0, f = 0, j = 0;
    while (src[i] && f < n)
    {
        if (src[i] == sep)
            f++;
        i++;
    }
    if (f == n)
    {
        while (src[i] && src[i] != sep)
        {
            if (j < len)
                out[j++] = src[i];
            i++;
        }
    }
    out[j] = 0;
    return j;
}
bool:NextItem(const src[], &pos, sep, out[], len)
{
    if (!src[pos])
        return false;
    new j = 0;
    while (src[pos] && src[pos] != sep)
    {
        if (j < len)
            out[j++] = src[pos];
        pos++;
    }
    out[j] = 0;
    if (src[pos] == sep)
        pos++;
    return true;
}
SplitKV(const item[], key[], klen, val[], vlen)
{
    new i = 0, j = 0;
    while (item[i] && item[i] != SEP_KV)
    {
        if (j < klen)
            key[j++] = item[i];
        i++;
    }
    key[j] = 0;
    j = 0;
    if (item[i] == SEP_KV)
    {
        i++;
        while (item[i])
        {
            if (j < vlen)
                val[j++] = item[i];
            i++;
        }
    }
    val[j] = 0;
}
bool:NextToken(const src[], &pos, out[], len)
{
    while (src[pos] == ' ' || src[pos] == 9)
        pos++;
    if (!src[pos] || src[pos] == ';' || (src[pos] == '/' && src[pos + 1] == '/'))
        return false;
    new j = 0;
    if (src[pos] == '"')
    {
        pos++;
        while (src[pos] && src[pos] != '"')
        {
            if (j < len)
                out[j++] = src[pos];
            pos++;
        }
        if (src[pos] == '"')
            pos++;
    }
    else
    {
        while (src[pos] && src[pos] != ' ' && src[pos] != 9)
        {
            if (j < len)
                out[j++] = src[pos];
            pos++;
        }
    }
    out[j] = 0;
    return true;
}
bool:IsUniqueAuth(const auth[])
{
    if (strlen(auth) < 8)
        return false;
    if (containi(auth, "LAN") != -1 || containi(auth, "PENDING") != -1 || containi(auth, "BOT") != -1
        || containi(auth, "HLTV") != -1 || containi(auth, "UNKNOWN") != -1 || containi(auth, "LOOPBACK") != -1
        || equal(auth, "STEAM_666:88:666"))
        return false;
    return true;
}
bool:IsImmune(id)
{
    return (get_pcvar_num(g_pcImmunity) && (get_user_flags(id) & ADMIN_IMMUNITY));
}
ExpireFrom(minutes)
{
    if (minutes <= 0)
        return 0;
    return get_systime() + minutes * 60;
}
FormatLeft(expire, out[], len)
{
    if (expire == 0)
    {
        copy(out, len, "permanent");
        return;
    }
    new left = (expire - get_systime()) / 60;
    if (left < 1)
        left = 1;
    if (left >= 1440)
        formatex(out, len, "%dd %dh", left / 1440, (left % 1440) / 60);
    else if (left >= 60)
        formatex(out, len, "%dh %dm", left / 60, left % 60);
    else
        formatex(out, len, "%dm", left);
}
LogText(const fmt[], any:...)
{
    new msg[1024];
    vformat(msg, charsmax(msg), fmt, 2);
    CleanStr(msg);
    log_to_file(LOG_FILE, "%s", msg);
}
LogPlayer(id, const prefix[], const detail[])
{
    LogText("%s %s <%s> <%s> | %s", prefix, g_szName[id], g_szAuth[id], g_szIp[id], detail);
}
NotifyAdmins(const key[], id, banId, const why[])
{
    if (!get_pcvar_num(g_pcAdminNotify))
        return;
    new players[32], num, admin;
    get_players(players, num, "ch");
    for (new i = 0; i < num; i++)
    {
        admin = players[i];
        if (admin != id && (get_user_flags(admin) & ADMIN_BAN))
            client_print(admin, print_chat, "%L", admin, key, g_szName[id], banId, why);
    }
}
BanFilePath(out[], len)
{
    formatex(out, len, "%s/%s", g_szDataDir, BAN_FILE);
}
AddMatchKey(const key[])
{
    if (g_iMatchCount >= MAX_MATCH || !key[0])
        return;
    new low[32];
    copy(low, charsmax(low), key);
    strtolower(low);
    for (new i = 0; i < g_iMatchCount; i++)
    {
        if (equal(g_szMatchKey[i], low))
            return;
    }
    copy(g_szMatchKey[g_iMatchCount], charsmax(g_szMatchKey[]), low);
    g_iMatchCount++;
}
AddComp(const name[])
{
    if (!name[0])
        return -1;
    new low[32], idx;
    copy(low, charsmax(low), name);
    strtolower(low);
    if (TrieGetCell(g_tCompIdx, low, idx))
        return idx;
    if (g_iCompCount >= MAX_COMP)
    {
        log_amx("[ACB] %s: more than %d fingerprint parts, ^"%s^" skipped", LIST_FILE, MAX_COMP, name);
        return -1;
    }
    idx = g_iCompCount++;
    copy(g_szComp[idx], charsmax(g_szComp[]), name);
    g_bCompInfo[idx] = (name[0] == '@');
    g_szCompKey[idx][0] = 0;
    if (g_bCompInfo[idx])
        copy(g_szCompKey[idx], charsmax(g_szCompKey[]), name[1]);
    else
        g_iCvarComps++;
    TrieSetCell(g_tCompIdx, low, idx);
    return idx;
}
AddCommon(idx, const value[])
{
    new v[VAL_LEN], key[VAL_LEN + 8];
    NormValue(value, v, charsmax(v));
    formatex(key, charsmax(key), "%d:%s", idx, v);
    TrieSetCell(g_tCommon, key, 1);
}
LoadLists()
{
    g_iCompCount  = 0;
    g_iCvarComps  = 0;
    g_iMatchCount = 0;
    TrieClear(g_tCompIdx);
    TrieClear(g_tCommon);
    TrieClear(g_tIgnoreName);
    TrieClear(g_tIgnoreValue);
    new dir[128], path[192];
    get_configsdir(dir, charsmax(dir));
    formatex(path, charsmax(path), "%s/%s", dir, LIST_FILE);
    new f = file_exists(path) ? fopen(path, "rt") : 0;
    if (!f)
    {
        log_amx("[ACB] %s not found, built-in defaults are used / файл не найден, используются встроенные списки", LIST_FILE);
        for (new i = 0; i < sizeof g_szDefMatch; i++)
            AddMatchKey(g_szDefMatch[i]);
        for (new i = 0; i < sizeof g_szDefComp; i++)
            AddComp(g_szDefComp[i]);
        TrieSetCell(g_tIgnoreName, "player", 1);
        TrieSetCell(g_tIgnoreName, "unnamed", 1);
    }
    else
    {
        new line[512], kind[16], a[64], b[64], name[64], pos, idx;
        while (!feof(f))
        {
            line[0] = 0;
            fgets(f, line, charsmax(line));
            if ((line[0] & 0xFF) == 0xEF && (line[1] & 0xFF) == 0xBB && (line[2] & 0xFF) == 0xBF)
                line[0] = line[1] = line[2] = ' ';
            CleanStr(line);
            trim(line);
            pos = 0;
            if (!NextToken(line, pos, kind, charsmax(kind)) || kind[0] == '#')
                continue;
            a[0] = 0;
            NextToken(line, pos, a, charsmax(a));
            if (!a[0])
            {
                log_amx("[ACB] %s: line without a value ^"%s^"", LIST_FILE, line);
                continue;
            }
            if (equali(kind, "setinfo"))
            {
                b[0] = 0;
                NextToken(line, pos, b, charsmax(b));
                if (equali(b, "match"))
                    AddMatchKey(a);
                else if (equali(b, "fp"))
                {
                    formatex(name, charsmax(name), "@%s", a);
                    idx = AddComp(name);
                    while (idx >= 0 && NextToken(line, pos, b, charsmax(b)))
                        AddCommon(idx, b);
                }
                else
                    log_amx("[ACB] %s: setinfo mode must be match or fp: ^"%s^"", LIST_FILE, line);
            }
            else if (equali(kind, "pc"))
            {
                idx = AddComp(a);
                while (idx >= 0 && NextToken(line, pos, b, charsmax(b)))
                    AddCommon(idx, b);
            }
            else if (equali(kind, "ignorename"))
            {
                NormName(a, name, charsmax(name));
                if (name[0])
                    TrieSetCell(g_tIgnoreName, name, 1);
            }
            else if (equali(kind, "ignorevalue"))
            {
                TrieSetCell(g_tIgnoreValue, a, 1);
            }
            else
                log_amx("[ACB] %s: unknown line ^"%s^"", LIST_FILE, line);
        }
        fclose(f);
    }
    new field[32];
    get_cvar_string("amx_password_field", field, charsmax(field));
    trim(field);
    if (field[0])
        AddMatchKey(field);
}
ResetPlayer(id)
{
    g_bIgnore[id]    = false;
    g_bInfo[id]      = false;
    g_szName[id][0]  = 0;
    g_szAuth[id][0]  = 0;
    g_szIp[id][0]    = 0;
    for (new k = 0; k < MAX_MATCH; k++)
        g_szMatchRaw[id][k][0] = 0;
    ResetPc(id);
    g_iMatchId[id]   = 0;
    g_iIpBanId[id]   = 0;
    g_bEnforced[id]  = false;
    g_bPending[id]   = false;
    g_iPendExpire[id] = 0;
    g_iPendParent[id] = 0;
    g_iPendShow[id]  = 0;
    g_szPendReason[id][0] = 0;
    g_szPendAdmin[id][0]  = 0;
}
ResetPc(id)
{
    remove_task(TASK_QUERY + id);
    remove_task(TASK_QTIMEOUT + id);
    for (new c = 0; c < MAX_COMP; c++)
    {
        g_szCompVal[id][c][0] = 0;
        g_iCompHash[id][c]    = 0;
        g_bCompRare[id][c]    = false;
    }
    g_iQueryPos[id]  = 0;
    g_iQuerySerial[id]++;
    g_iAnswers[id]   = 0;
    g_bPcStarted[id] = false;
    g_bPcDone[id]    = false;
    g_szFpHash[id][0] = 0;
    g_iRareOwn[id]   = 0;
}
bool:IsRare(idx, const v[])
{
    if (!v[0] || equal(v, V_BAD) || equal(v, V_PRIV))
        return false;
    new key[VAL_LEN + 8];
    formatex(key, charsmax(key), "%d:%s", idx, v);
    if (TrieKeyExists(g_tCommon, key))
        return false;
    return true;
}
SetComp(id, idx, const v[])
{
    copy(g_szCompVal[id][idx], charsmax(g_szCompVal[][]), v);
    g_iCompHash[id][idx] = ValHash(g_szCompVal[id][idx]);
    g_bCompRare[id][idx] = IsRare(idx, g_szCompVal[id][idx]);
}
bool:MatchUsable(const raw[])
{
    if (strlen(raw) < 2)
        return false;
    if (TrieKeyExists(g_tIgnoreValue, raw))
        return false;
    if (g_pSvPassword)
    {
        new pass[64];
        get_pcvar_string(g_pSvPassword, pass, charsmax(pass));
        if (pass[0] && equal(pass, raw))
            return false;
    }
    return true;
}
CollectInfo(id)
{
    new raw[64], v[VAL_LEN];
    get_user_name(id, g_szName[id], charsmax(g_szName[]));
    CleanStr(g_szName[id]);
    get_user_authid(id, g_szAuth[id], charsmax(g_szAuth[]));
    CleanStr(g_szAuth[id]);
    get_user_ip(id, g_szIp[id], charsmax(g_szIp[]), 1);
    for (new k = 0; k < g_iMatchCount; k++)
    {
        get_user_info(id, g_szMatchKey[k], g_szMatchRaw[id][k], charsmax(g_szMatchRaw[][]));
        CleanStr(g_szMatchRaw[id][k]);
        trim(g_szMatchRaw[id][k]);
    }
    for (new c = 0; c < g_iCompCount; c++)
    {
        if (!g_bCompInfo[c])
            continue;
        get_user_info(id, g_szCompKey[c], raw, charsmax(raw));
        NormValue(raw, v, charsmax(v));
        SetComp(id, c, v);
    }
    g_bInfo[id] = true;
}
UpdateFpHash(id)
{
    new h1 = -2128831035, h2 = 19088743;
    g_iRareOwn[id] = 0;
    for (new c = 0; c < g_iCompCount; c++)
    {
        h1 = FnvStr(g_szComp[c], h1);
        h2 = FnvStr(g_szComp[c], h2);
        h1 = FnvChar('=', h1);
        h2 = FnvChar('=', h2);
        if (g_iCompHash[id][c])
        {
            h1 = FnvStr(g_szCompVal[id][c], h1);
            h2 = FnvStr(g_szCompVal[id][c], h2);
            if (g_bCompRare[id][c])
                g_iRareOwn[id]++;
        }
        else
        {
            h1 = FnvChar('?', h1);
            h2 = FnvChar('?', h2);
        }
        h1 = FnvChar(';', h1);
        h2 = FnvChar(';', h2);
    }
    Hex32(h1, g_szFpHash[id], 0);
    Hex32(h2, g_szFpHash[id], 8);
}
AddKey(const key[], idx, expire)
{
    new old;
    if (TrieGetCell(g_tIndex, key, old))
    {
        new oldExpire = ArrayGetCell(g_aBanExpiry, old);
        if (!oldExpire || (expire && oldExpire >= expire && oldExpire > get_systime()))
            return;
    }
    TrieSetCell(g_tIndex, key, idx);
}
IndexRec(idx)
{
    new key[160], nm[64], item[80], k[32], v[HASH_LEN + 4], pos = 0;
    new expire = g_Rec[br_Expire];
    formatex(key, charsmax(key), "b:%d", g_Rec[br_Id]);
    if (!TrieKeyExists(g_tIndex, key))
        TrieSetCell(g_tIndex, key, idx);
    if (IsUniqueAuth(g_Rec[br_Auth]))
    {
        formatex(key, charsmax(key), "a:%s", g_Rec[br_Auth]);
        AddKey(key, idx, expire);
    }
    NormName(g_Rec[br_Name], nm, charsmax(nm));
    if (nm[0])
    {
        formatex(key, charsmax(key), "n:%s", nm);
        AddKey(key, idx, expire);
    }
    if (g_Rec[br_Ip][0])
    {
        formatex(key, charsmax(key), "i:%s", g_Rec[br_Ip]);
        AddKey(key, idx, expire);
    }
    if (g_Rec[br_Hash][0])
    {
        formatex(key, charsmax(key), "f:%s", g_Rec[br_Hash]);
        AddKey(key, idx, expire);
    }
    while (NextItem(g_Rec[br_Match], pos, SEP_ITEM, item, charsmax(item)))
    {
        SplitKV(item, k, charsmax(k), v, charsmax(v));
        if (!k[0] || !v[0])
            continue;
        formatex(key, charsmax(key), "s:%s=%s", k, v);
        AddKey(key, idx, expire);
    }
}
StoreBan()
{
    new idx = ArraySize(g_aBans);
    ArrayPushArray(g_aBans, g_Rec);
    ArrayPushCell(g_aBanExpiry, g_Rec[br_Expire]);
    ArrayPushArray(g_aBanComp, g_Rec[br_Comp]);
    ArrayPushString(g_aBanIp, g_Rec[br_Ip]);
    IndexRec(idx);
}
LoadBans()
{
    ArrayClear(g_aBans);
    ArrayClear(g_aBanExpiry);
    ArrayClear(g_aBanComp);
    ArrayClear(g_aBanIp);
    TrieClear(g_tIndex);
    new keepNext = g_iNextId;
    g_iNextId = 1;
    new path[192];
    BanFilePath(path, charsmax(path));
    if (!file_exists(path))
    {
        if (g_iNextId < keepNext)
            g_iNextId = keepNext;
        return 0;
    }
    new f = fopen(path, "rt");
    if (!f)
    {
        log_amx("[ACB] can not open %s", path);
        if (g_iNextId < keepNext)
            g_iNextId = keepNext;
        return 0;
    }
    new num[16], item[96], k[32], v[VAL_LEN + 4], pos, l, comp;
    new expired = 0, now = get_systime();
    while (!feof(f))
    {
        g_szLine[0] = 0;
        fgets(f, g_szLine, charsmax(g_szLine));
        l = strlen(g_szLine);
        while (l > 0 && (g_szLine[l - 1] == 10 || g_szLine[l - 1] == 13))
            g_szLine[--l] = 0;
        if (equal(g_szLine, "#next ", 6))
        {
            l = str_to_num(g_szLine[6]);
            if (l > g_iNextId)
                g_iNextId = l;
            continue;
        }
        if (!g_szLine[0] || g_szLine[0] == ';' || g_szLine[0] == '#')
            continue;
        arrayset(g_Rec, 0, BanRec);
        GetField(g_szLine, 0, SEP_FIELD, num, charsmax(num));
        g_Rec[br_Id] = str_to_num(num);
        if (g_Rec[br_Id] <= 0)
            continue;
        if (g_Rec[br_Id] >= g_iNextId)
            g_iNextId = g_Rec[br_Id] + 1;
        GetField(g_szLine, 1, SEP_FIELD, num, charsmax(num));
        g_Rec[br_Created] = str_to_num(num);
        GetField(g_szLine, 2, SEP_FIELD, num, charsmax(num));
        g_Rec[br_Expire] = str_to_num(num);
        if (g_Rec[br_Expire] < 0 || (g_Rec[br_Expire] > 0 && g_Rec[br_Expire] <= now))
        {
            expired++;
            continue;
        }
        GetField(g_szLine, 3, SEP_FIELD, num, charsmax(num));
        g_Rec[br_Parent] = str_to_num(num);
        GetField(g_szLine, 4, SEP_FIELD, g_Rec[br_Admin], charsmax(g_Rec[br_Admin]));
        GetField(g_szLine, 5, SEP_FIELD, g_Rec[br_Name], charsmax(g_Rec[br_Name]));
        GetField(g_szLine, 6, SEP_FIELD, g_Rec[br_Auth], charsmax(g_Rec[br_Auth]));
        GetField(g_szLine, 7, SEP_FIELD, g_Rec[br_Ip], charsmax(g_Rec[br_Ip]));
        GetField(g_szLine, 8, SEP_FIELD, g_Rec[br_Reason], charsmax(g_Rec[br_Reason]));
        GetField(g_szLine, 9, SEP_FIELD, g_Rec[br_Hash], charsmax(g_Rec[br_Hash]));
        GetField(g_szLine, 10, SEP_FIELD, g_Rec[br_Match], charsmax(g_Rec[br_Match]));
        GetField(g_szLine, 11, SEP_FIELD, g_szLine2, charsmax(g_szLine2));
        pos = 0;
        while (NextItem(g_szLine2, pos, SEP_ITEM, item, charsmax(item)))
        {
            SplitKV(item, k, charsmax(k), v, charsmax(v));
            strtolower(k);
            if (k[0] && TrieGetCell(g_tCompIdx, k, comp))
                g_Rec[br_Comp + comp] = ValHash(v);
        }
        StoreBan();
    }
    fclose(f);
    if (g_iNextId < keepNext)
        g_iNextId = keepNext;
    return expired;
}
RewriteBans(skipId)
{
    new path[192], tmp[200], num[16];
    BanFilePath(path, charsmax(path));
    if (!file_exists(path))
        return;
    formatex(tmp, charsmax(tmp), "%s.tmp", path);
    new fin = fopen(path, "rt");
    if (!fin)
        return;
    new fout = fopen(tmp, "wt");
    if (!fout)
    {
        fclose(fin);
        return;
    }
    new now = get_systime(), id, expire, l;
    new bool:nl = true;
    while (!feof(fin))
    {
        g_szLine[0] = 0;
        fgets(fin, g_szLine, charsmax(g_szLine));
        if (!g_szLine[0] || equal(g_szLine, "#next", 5))
            continue;
        if (g_szLine[0] != ';' && g_szLine[0] != '#' && g_szLine[0] != 10 && g_szLine[0] != 13)
        {
            GetField(g_szLine, 0, SEP_FIELD, num, charsmax(num));
            id = str_to_num(num);
            GetField(g_szLine, 2, SEP_FIELD, num, charsmax(num));
            expire = str_to_num(num);
            if (id == skipId || expire < 0 || (expire > 0 && expire <= now))
                continue;
        }
        fputs(fout, g_szLine);
        l = strlen(g_szLine);
        nl = (l > 0 && g_szLine[l - 1] == 10);
    }
    if (!nl)
        fputs(fout, "^n");
    formatex(g_szLine, charsmax(g_szLine), "#next %d^n", g_iNextId);
    fputs(fout, g_szLine);
    fclose(fin);
    fclose(fout);
    delete_file(path);
    rename_file(tmp, path, 1);
}
CreateBan(id, expire, const reason[], const admin[], parent)
{
    arrayset(g_Rec, 0, BanRec);
    g_Rec[br_Id]      = g_iNextId++;
    g_Rec[br_Created] = get_systime();
    g_Rec[br_Expire]  = expire;
    g_Rec[br_Parent]  = parent;
    copy(g_Rec[br_Admin],  charsmax(g_Rec[br_Admin]),  admin);
    copy(g_Rec[br_Name],   charsmax(g_Rec[br_Name]),   g_szName[id]);
    copy(g_Rec[br_Auth],   charsmax(g_Rec[br_Auth]),   g_szAuth[id]);
    copy(g_Rec[br_Ip],     charsmax(g_Rec[br_Ip]),     g_szIp[id]);
    copy(g_Rec[br_Reason], charsmax(g_Rec[br_Reason]), reason);
    CleanStr(g_Rec[br_Admin]);
    CleanStr(g_Rec[br_Reason]);
    UpdateFpHash(id);
    copy(g_Rec[br_Hash], charsmax(g_Rec[br_Hash]), g_szFpHash[id]);
    new len = 0, h[HASH_LEN];
    for (new k = 0; k < g_iMatchCount; k++)
    {
        if (!MatchUsable(g_szMatchRaw[id][k]))
            continue;
        Hash64(g_szMatchRaw[id][k], h);
        AddStr(g_Rec[br_Match], len, charsmax(g_Rec[br_Match]), g_szMatchKey[k]);
        AddChar(g_Rec[br_Match], len, charsmax(g_Rec[br_Match]), SEP_KV);
        AddStr(g_Rec[br_Match], len, charsmax(g_Rec[br_Match]), h);
        AddChar(g_Rec[br_Match], len, charsmax(g_Rec[br_Match]), SEP_ITEM);
    }
    for (new c = 0; c < g_iCompCount; c++)
        g_Rec[br_Comp + c] = g_iCompHash[id][c];
    StoreBan();
    len = formatex(g_szLine, charsmax(g_szLine), "%d%c%d%c%d%c%d%c%s%c%s%c%s%c%s%c%s%c%s%c%s%c",
        g_Rec[br_Id], SEP_FIELD, g_Rec[br_Created], SEP_FIELD, g_Rec[br_Expire], SEP_FIELD,
        g_Rec[br_Parent], SEP_FIELD, g_Rec[br_Admin], SEP_FIELD, g_Rec[br_Name], SEP_FIELD,
        g_Rec[br_Auth], SEP_FIELD, g_Rec[br_Ip], SEP_FIELD, g_Rec[br_Reason], SEP_FIELD,
        g_Rec[br_Hash], SEP_FIELD, g_Rec[br_Match], SEP_FIELD);
    for (new c = 0; c < g_iCompCount; c++)
    {
        if (!g_iCompHash[id][c])
            continue;
        AddStr(g_szLine, len, charsmax(g_szLine), g_szComp[c]);
        AddChar(g_szLine, len, charsmax(g_szLine), SEP_KV);
        AddStr(g_szLine, len, charsmax(g_szLine), g_szCompVal[id][c]);
        AddChar(g_szLine, len, charsmax(g_szLine), SEP_ITEM);
    }
    AddChar(g_szLine, len, charsmax(g_szLine), 10);
    new path[192];
    BanFilePath(path, charsmax(path));
    new bool:fresh = !file_exists(path);
    new f = fopen(path, "at");
    if (f)
    {
        if (fresh)
        {
            fputs(f, "; Simple AntiCheat fingerprint bans. Do not edit while the server is running.^n");
            fputs(f, "; Баны по отпечатку Simple AntiCheat. Не редактируйте при запущенном сервере.^n");
        }
        fputs(f, g_szLine);
        fclose(f);
    }
    else
        log_amx("[ACB] can not write %s", path);
    new left[32], answered = 0;
    for (new c = 0; c < g_iCompCount; c++)
    {
        if (g_iCompHash[id][c])
            answered++;
    }
    FormatLeft(expire, left, charsmax(left));
    LogText("[Ban #%d] %s <%s> <%s> | by %s | %s | %s | parent #%d | fp %s, %d/%d parts, %d rare",
        g_Rec[br_Id], g_szName[id], g_szAuth[id], g_szIp[id], admin, reason, left, parent,
        g_szFpHash[id], answered, g_iCompCount, g_iRareOwn[id]);
    return g_Rec[br_Id];
}
FindBanIdx(banId)
{
    new key[16], idx;
    formatex(key, charsmax(key), "b:%d", banId);
    if (!TrieGetCell(g_tIndex, key, idx))
        return -1;
    ArrayGetArray(g_aBans, idx, g_Rec);
    return idx;
}
LookupKey(const key[])
{
    new idx;
    if (!TrieGetCell(g_tIndex, key, idx))
        return -1;
    new expire = ArrayGetCell(g_aBanExpiry, idx);
    return (!expire || expire > get_systime()) ? idx : -1;
}
CheckStrong(id, why[], len)
{
    new key[160], idx, nm[64], h[HASH_LEN];
    if (get_pcvar_num(g_pcMatchAuth) && IsUniqueAuth(g_szAuth[id]))
    {
        formatex(key, charsmax(key), "a:%s", g_szAuth[id]);
        if ((idx = LookupKey(key)) >= 0)
        {
            formatex(why, len, "SteamID %s", g_szAuth[id]);
            return idx;
        }
    }
    if (get_pcvar_num(g_pcMatchName))
    {
        NormName(g_szName[id], nm, charsmax(nm));
        if (strlen(nm) >= get_pcvar_num(g_pcNameMin) && !TrieKeyExists(g_tIgnoreName, nm))
        {
            formatex(key, charsmax(key), "n:%s", nm);
            if ((idx = LookupKey(key)) >= 0)
            {
                formatex(why, len, "nick %s", g_szName[id]);
                return idx;
            }
        }
    }
    if (get_pcvar_num(g_pcMatchSetinfo))
    {
        for (new k = 0; k < g_iMatchCount; k++)
        {
            if (!MatchUsable(g_szMatchRaw[id][k]))
                continue;
            Hash64(g_szMatchRaw[id][k], h);
            formatex(key, charsmax(key), "s:%s=%s", g_szMatchKey[k], h);
            if ((idx = LookupKey(key)) >= 0)
            {
                formatex(why, len, "setinfo %s", g_szMatchKey[k]);
                return idx;
            }
        }
    }
    return -1;
}
CheckIp(id)
{
    g_iIpBanId[id] = 0;
    if (get_pcvar_num(g_pcIpMode) <= 0 || !g_szIp[id][0])
        return;
    new key[32], idx;
    formatex(key, charsmax(key), "i:%s", g_szIp[id]);
    if ((idx = LookupKey(key)) < 0)
        return;
    new rec[BanRec];
    ArrayGetArray(g_aBans, idx, rec);
    g_iIpBanId[id] = rec[br_Id];
    new detail[64];
    formatex(detail, charsmax(detail), "IP matches ban #%d (no ban by IP alone)", rec[br_Id]);
    LogPlayer(id, "[IP]", detail);
    NotifyAdmins("ACB_ADMIN_IP", id, rec[br_Id], "IP");
}
FindSimilar(id, &bestPct, &bestMatched, &bestCompared)
{
    bestPct = 0;
    bestMatched = 0;
    bestCompared = 0;
    new n = ArraySize(g_aBans);
    new minCmp  = max(1, get_pcvar_num(g_pcPcMin));
    new rareMin = get_pcvar_num(g_pcPcRare);
    
    if (!n || g_iRareOwn[id] < rareMin || g_iCompCount < minCmp)
        return -1;
    new knownParts[MAX_COMP], knownCount;
    for (new part = 0; part < g_iCompCount; part++)
    {
        if (g_iCompHash[id][part])
            knownParts[knownCount++] = part;
    }
    if (knownCount < minCmp)
        return -1;
    new pct     = get_pcvar_num(g_pcPcPercent);
    new pctIp   = get_pcvar_num(g_pcPcPercentIp);
    new bool:matchIp = (get_pcvar_num(g_pcIpMode) >= 2 && g_szIp[id][0] != 0);
    new best = -1, compared, matched, rare, need, part, banHash, expire, score;
    new now = get_systime();
    new comps[MAX_COMP], ip[16];
    for (new i = 0; i < n; i++)
    {
        expire = ArrayGetCell(g_aBanExpiry, i);
        if (expire && expire <= now)
            continue;
        ArrayGetArray(g_aBanComp, i, comps);
        compared = 0;
        matched  = 0;
        rare     = 0;
        for (new c = 0; c < knownCount; c++)
        {
            part = knownParts[c];
            banHash = comps[part];
            if (!banHash)
                continue;
            compared++;
            if (g_iCompHash[id][part] == banHash)
            {
                matched++;
                if (g_bCompRare[id][part])
                    rare++;
            }
        }
        if (compared < minCmp || rare < rareMin)
            continue;
        need = pct;
        if (matchIp)
        {
            ArrayGetString(g_aBanIp, i, ip, charsmax(ip));
            if (equal(g_szIp[id], ip))
                need = pctIp;
        }
        score = matched * 100;
        if (score < need * compared)
            continue;
        score /= compared;
        if (score > bestPct)
        {
            bestPct      = score;
            bestMatched  = matched;
            bestCompared = compared;
            best         = i;
        }
    }
    return best;
}
bool:HasNewIdentifiers(id)
{
    new key[160], nm[64], h[HASH_LEN];
    if (IsUniqueAuth(g_szAuth[id]))
    {
        formatex(key, charsmax(key), "a:%s", g_szAuth[id]);
        if (LookupKey(key) < 0)
            return true;
    }
    NormName(g_szName[id], nm, charsmax(nm));
    if (strlen(nm) >= get_pcvar_num(g_pcNameMin) && !TrieKeyExists(g_tIgnoreName, nm))
    {
        formatex(key, charsmax(key), "n:%s", nm);
        if (LookupKey(key) < 0)
            return true;
    }
    for (new k = 0; k < g_iMatchCount; k++)
    {
        if (!MatchUsable(g_szMatchRaw[id][k]))
            continue;
        Hash64(g_szMatchRaw[id][k], h);
        formatex(key, charsmax(key), "s:%s=%s", g_szMatchKey[k], h);
        if (LookupKey(key) < 0)
            return true;
    }
    if (g_bPcDone[id] && g_iRareOwn[id] >= get_pcvar_num(g_pcPcRare))
    {
        formatex(key, charsmax(key), "f:%s", g_szFpHash[id]);
        if (LookupKey(key) < 0)
            return true;
    }
    return false;
}
Enforce(id, idx, const why[])
{
    if (g_bEnforced[id] || g_bPending[id] || !get_pcvar_num(g_pcEnable))
        return;
    new rec[BanRec];
    ArrayGetArray(g_aBans, idx, rec);
    new detail[192];
    formatex(detail, charsmax(detail), "matches ban #%d (%s, banned as %s <%s>)", rec[br_Id], why, rec[br_Name], rec[br_Auth]);
    g_bEnforced[id] = true;
    g_iMatchId[id]  = rec[br_Id];
    if (IsImmune(id))
    {
        LogPlayer(id, "[Immune]", detail);
        NotifyAdmins("ACB_ADMIN_IMMUNE", id, rec[br_Id], why);
        return;
    }
    LogPlayer(id, "[Match]", detail);
    if (get_pcvar_num(g_pcNotify))
        client_print(0, print_chat, "%L", LANG_PLAYER, "ACB_MATCH", g_szName[id], rec[br_Id], why);
    new reason[96];
    formatex(reason, charsmax(reason), "Ban evasion #%d (%s)", rec[br_Id], why);
    new chain = get_pcvar_num(g_pcChain);
    if (chain >= 1 && HasNewIdentifiers(id))
    {
        g_bEnforced[id] = false;
        new Float:wait = 0.0;
        if (chain >= 2 && !g_bPcDone[id])
            wait = get_pcvar_float(g_pcChainWait);
        QueueBan(id, rec[br_Expire], reason, "AutoMatch", rec[br_Id], rec[br_Id], wait);
        return;
    }
    KickBanned(id, rec[br_Id], rec[br_Reason], rec[br_Expire]);
}
CheckFingerprint(id)
{
    if (g_bEnforced[id] || g_bPending[id] || !get_pcvar_num(g_pcEnable))
        return;
    new why[96], idx;
    if (get_pcvar_num(g_pcMatchHash) && g_iRareOwn[id] >= get_pcvar_num(g_pcPcRare))
    {
        new key[24];
        formatex(key, charsmax(key), "f:%s", g_szFpHash[id]);
        if ((idx = LookupKey(key)) >= 0)
        {
            formatex(why, charsmax(why), "PC fingerprint %s", g_szFpHash[id]);
            Enforce(id, idx, why);
            return;
        }
    }
    if (get_pcvar_num(g_pcMatchSimilar))
    {
        new pct, matched, compared;
        idx = FindSimilar(id, pct, matched, compared);
        if (idx >= 0)
        {
            formatex(why, charsmax(why), "PC fingerprint %d%% (%d/%d)", pct, matched, compared);
            Enforce(id, idx, why);
        }
    }
}
QueueBan(id, expire, const reason[], const admin[], parent, showId, Float:wait)
{
    if (g_bPending[id])
        return;
    g_bPending[id]    = true;
    g_bEnforced[id]   = true;
    g_iPendExpire[id] = expire;
    g_iPendParent[id] = parent;
    g_iPendShow[id]   = showId;
    copy(g_szPendReason[id], charsmax(g_szPendReason[]), reason);
    copy(g_szPendAdmin[id], charsmax(g_szPendAdmin[]), admin);
    if (!g_bInfo[id])
        CollectInfo(id);
    remove_task(TASK_BAN + id);
    if (wait <= 0.0 || g_bPcDone[id] || (!is_user_connected(id) && !is_user_connecting(id)))
    {
        FinalizeBan(id, true);
        return;
    }
    if (is_user_connected(id) && !g_bPcStarted[id])
    {
        remove_task(TASK_QUERY + id);
        StartQueries(id);
    }
    if (g_bPending[id])
        set_task(wait, "task_FinalizeBan", TASK_BAN + id);
}
public task_FinalizeBan(taskid)
{
    FinalizeBan(taskid - TASK_BAN, true);
}
FinalizeBan(id, bool:kick)
{
    if (id < 1 || id >= MAXP || !g_bPending[id])
        return;
    g_bPending[id] = false;
    g_bEnforced[id] = true;
    remove_task(TASK_BAN + id);
    new newId = CreateBan(id, g_iPendExpire[id], g_szPendReason[id], g_szPendAdmin[id], g_iPendParent[id]);
    new show = g_iPendShow[id] ? g_iPendShow[id] : newId;
    if (!g_iPendShow[id] && get_pcvar_num(g_pcNotify) && !equal(g_szPendAdmin[id], "AntiCheat"))
        client_print(0, print_chat, "%L", LANG_PLAYER, "ACB_BANNED", g_szName[id], newId);
    if (kick)
        KickBanned(id, show, g_szPendReason[id], g_iPendExpire[id]);
}
KickBanned(id, banId, const reason[], expire)
{
    if (!is_user_connected(id) && !is_user_connecting(id))
        return;
    new msg[192], num[12], left[32], r[96], contact[64];
    get_pcvar_string(g_pcKickMsg, msg, charsmax(msg));
    if (!msg[0])
        copy(msg, charsmax(msg), DEF_KICK_MSG);
    num_to_str(banId, num, charsmax(num));
    FormatLeft(expire, left, charsmax(left));
    copy(r, charsmax(r), reason);
    get_pcvar_string(g_pcContact, contact, charsmax(contact));
    replace_all(msg, charsmax(msg), "[id]", num);
    replace_all(msg, charsmax(msg), "[time]", left);
    replace_all(msg, charsmax(msg), "[reason]", r);
    replace_all(msg, charsmax(msg), "[contact]", contact);
    SafeMsg(msg);
    trim(msg);
    server_cmd("kick #%d ^"%s^"", get_user_userid(id), msg);
}
StartQueries(id)
{
    if (g_bPcStarted[id] || g_bIgnore[id] || !is_user_connected(id))
        return;
    g_bPcStarted[id] = true;
    g_iQueryPos[id]  = 0;
    g_iAnswers[id]   = 0;
    g_iQuerySerial[id]++;
    if (g_iCvarComps <= 0)
    {
        PcDone(id);
        return;
    }
    SendBatch(id);
}
public task_StartQueries(taskid)
{
    StartQueries(taskid - TASK_QUERY);
}
SendBatch(id)
{
    if (!is_user_connected(id))
        return;
    new batch = get_pcvar_num(g_pcQueryBatch);
    if (batch < 1)
        batch = 1;
    new param[2], sent = 0;
    param[1] = g_iQuerySerial[id];
    while (g_iQueryPos[id] < g_iCompCount && sent < batch)
    {
        new c = g_iQueryPos[id]++;
        if (g_bCompInfo[c])
            continue;
        param[0] = c;
        query_client_cvar(id, g_szComp[c], "cb_Comp", 2, param);
        sent++;
    }
    if (g_iQueryPos[id] < g_iCompCount)
    {
        new Float:delay = get_pcvar_float(g_pcQueryDelay);
        if (delay < 0.1)
            delay = 0.1;
        set_task(delay, "task_SendBatch", TASK_QUERY + id);
    }
    else
    {
        new Float:timeout = get_pcvar_float(g_pcQueryTimeout);
        if (timeout < 1.0)
            timeout = 1.0;
        set_task(timeout, "task_QueryTimeout", TASK_QTIMEOUT + id);
    }
}
public task_SendBatch(taskid)
{
    SendBatch(taskid - TASK_QUERY);
}
public cb_Comp(id, const cvar[], const value[], const param[])
{
    if (id < 1 || id >= MAXP || !is_user_connected(id) || g_bPcDone[id])
        return;
    new c = param[0];
    if (param[1] != g_iQuerySerial[id] || c < 0 || c >= g_iCompCount || g_bCompInfo[c])
        return;
    if (!equali(cvar, g_szComp[c]) || g_iCompHash[id][c])
        return;
    new v[VAL_LEN];
    if (equal(value, "Bad CVAR request"))
        copy(v, charsmax(v), V_BAD);
    else if (equal(value, "CVAR is privileged"))
        copy(v, charsmax(v), V_PRIV);
    else
        NormValue(value, v, charsmax(v));
    SetComp(id, c, v);
    if (++g_iAnswers[id] >= g_iCvarComps)
    {
        remove_task(TASK_QTIMEOUT + id);
        PcDone(id);
    }
}
public task_QueryTimeout(taskid)
{
    new id = taskid - TASK_QTIMEOUT;
    if (!is_user_connected(id) || g_bPcDone[id])
        return;
    PcDone(id);
}
PcDone(id)
{
    g_bPcDone[id] = true;
    UpdateFpHash(id);
    if (g_bPending[id])
    {
        FinalizeBan(id, true);
        return;
    }
    CheckFingerprint(id);
}
public client_connect(id)
{
    ResetPlayer(id);
    if (is_user_bot(id) || is_user_hltv(id))
        g_bIgnore[id] = true;
}
#if AMXX_VERSION_NUM < 190
public client_authorized(id)
#else
public client_authorized(id, const authid[])
#endif
{
    if (g_bIgnore[id] || !get_pcvar_num(g_pcEnable))
        return;
    CollectInfo(id);
    CheckIp(id);
    new why[96];
    new idx = CheckStrong(id, why, charsmax(why));
    if (idx >= 0)
        Enforce(id, idx, why);
}
public client_putinserver(id)
{
    if (is_user_bot(id) || is_user_hltv(id))
    {
        g_bIgnore[id] = true;
        return;
    }
    if (!get_pcvar_num(g_pcEnable))
        return;
    if (!g_bInfo[id])
        CollectInfo(id);
    remove_task(TASK_QUERY + id);
    if (g_bPending[id])
        StartQueries(id);
    else if (!g_bEnforced[id])
        set_task(get_pcvar_float(g_pcQueryStart), "task_StartQueries", TASK_QUERY + id);
}
public client_infochanged(id)
{
    if (!is_user_connected(id) || g_bIgnore[id] || g_bEnforced[id] || !g_bInfo[id] || !get_pcvar_num(g_pcEnable))
        return;
    new name[32];
    get_user_info(id, "name", name, charsmax(name));
    CleanStr(name);
    if (!equal(name, g_szName[id]))
        copy(g_szName[id], charsmax(g_szName[]), name);
    for (new k = 0; k < g_iMatchCount; k++)
    {
        get_user_info(id, g_szMatchKey[k], g_szMatchRaw[id][k], charsmax(g_szMatchRaw[][]));
        CleanStr(g_szMatchRaw[id][k]);
        trim(g_szMatchRaw[id][k]);
    }
    new why[96];
    new idx = CheckStrong(id, why, charsmax(why));
    if (idx >= 0)
        Enforce(id, idx, why);
}
#if AMXX_VERSION_NUM < 183
public client_disconnect(id)
#else
public client_disconnected(id)
#endif
{
    if (g_bPending[id])
        FinalizeBan(id, false);
    remove_task(TASK_BAN + id);
    ResetPlayer(id);
}
public sac_on_punish(id, flag, const reason[], bool:ban)
{
    #pragma unused flag
    if (!get_pcvar_num(g_pcEnable))
        return PLUGIN_CONTINUE;
    new mode = get_pcvar_num(g_pcMode);
    if (mode <= 0 || (mode == 2 && !ban))
        return PLUGIN_CONTINUE;
    if (id < 1 || id >= MAXP || g_bIgnore[id] || (!is_user_connected(id) && !is_user_connecting(id)))
        return PLUGIN_CONTINUE;
    if (g_bPending[id])
        return PLUGIN_HANDLED;
    QueueBan(id, ExpireFrom(get_pcvar_num(g_pcBanTime)), reason, "AntiCheat", 0, 0, get_pcvar_float(g_pcBanWait));
    return PLUGIN_HANDLED;
}
public native_fp_ban(plugin, params)
{
    #pragma unused plugin, params
    new id = get_param(1);
    if (id < 1 || id >= MAXP || g_bIgnore[id] || (!is_user_connected(id) && !is_user_connecting(id)))
        return 0;
    if (g_bPending[id])
        return 1;
    new minutes = get_param(2);
    if (minutes < 0)
        minutes = get_pcvar_num(g_pcBanTime);
    new reason[96], admin[32];
    get_string(3, reason, charsmax(reason));
    get_string(4, admin, charsmax(admin));
    if (!reason[0])
        copy(reason, charsmax(reason), "Banned by plugin");
    QueueBan(id, ExpireFrom(minutes), reason, admin, 0, 0, get_pcvar_float(g_pcBanWait));
    return 1;
}
public native_fp_get_match(plugin, params)
{
    #pragma unused plugin, params
    new id = get_param(1);
    if (id < 1 || id >= MAXP)
        return 0;
    return g_iMatchId[id];
}
public cmd_Ban(id, level, cid)
{
    if (!cmd_access(id, level, cid, 2))
        return PLUGIN_HANDLED;
    new arg[32], tmp[64], reason[96], admin[32];
    read_argv(1, arg, charsmax(arg));
    new target = cmd_target(id, arg, CMDTARGET_OBEY_IMMUNITY | CMDTARGET_NO_BOTS);
    if (!target)
        return PLUGIN_HANDLED;
    new minutes = get_pcvar_num(g_pcBanTime);
    new argc = read_argc(), first = 2;
    if (argc > 2)
    {
        read_argv(2, tmp, charsmax(tmp));
        if (is_str_num(tmp))
        {
            minutes = str_to_num(tmp);
            first = 3;
        }
    }
    new len = 0;
    for (new i = first; i < argc; i++)
    {
        read_argv(i, tmp, charsmax(tmp));
        if (len)
            AddChar(reason, len, charsmax(reason), ' ');
        AddStr(reason, len, charsmax(reason), tmp);
    }
    if (!reason[0])
        copy(reason, charsmax(reason), "Banned by admin");
    CleanStr(reason);
    if (id)
        get_user_name(id, admin, charsmax(admin));
    else
        copy(admin, charsmax(admin), "SERVER");
    if (g_bPending[target])
    {
        console_print(id, "[ACB] the ban of this player is already being written");
        return PLUGIN_HANDLED;
    }
    QueueBan(target, ExpireFrom(minutes), reason, admin, 0, 0, get_pcvar_float(g_pcBanWait));
    new name[32], left[32];
    get_user_name(target, name, charsmax(name));
    FormatLeft(ExpireFrom(minutes), left, charsmax(left));
    console_print(id, "[ACB] %s: fingerprint ban (%s) queued, PC values are collected first", name, left);
    return PLUGIN_HANDLED;
}
public cmd_Unban(id, level, cid)
{
    if (!cmd_access(id, level, cid, 2))
        return PLUGIN_HANDLED;
    new arg[16];
    read_argv(1, arg, charsmax(arg));
    new banId = str_to_num(arg);
    if (banId <= 0 || FindBanIdx(banId) < 0)
    {
        console_print(id, "[ACB] ban #%s not found (or already expired)", arg);
        return PLUGIN_HANDLED;
    }
    new name[32];
    copy(name, charsmax(name), g_Rec[br_Name]);
    RewriteBans(banId);
    LoadBans();
    new admin[32];
    if (id)
        get_user_name(id, admin, charsmax(admin));
    else
        copy(admin, charsmax(admin), "SERVER");
    LogText("[Unban #%d] %s | by %s", banId, name, admin);
    console_print(id, "[ACB] ban #%d (%s) removed. Linked bans (parent #%d) stay, remove them too if needed.", banId, name, banId);
    return PLUGIN_HANDLED;
}
public cmd_List(id, level, cid)
{
    if (!cmd_access(id, level, cid, 1))
        return PLUGIN_HANDLED;
    new arg[8];
    read_argv(1, arg, charsmax(arg));
    new page = str_to_num(arg);
    if (page < 1)
        page = 1;
    new n = ArraySize(g_aBans), active = 0, now = get_systime(), expire;
    for (new i = 0; i < n; i++)
    {
        expire = ArrayGetCell(g_aBanExpiry, i);
        if (!expire || expire > now)
            active++;
    }
    new pages = (active + 9) / 10;
    console_print(id, "[ACB] fingerprint bans: %d, page %d/%d (newest first)", active, page, pages ? pages : 1);
    new skip = (page - 1) * 10, shown = 0, left[32];
    for (new i = n - 1; i >= 0 && shown < 10; i--)
    {
        expire = ArrayGetCell(g_aBanExpiry, i);
        if (expire && expire <= now)
            continue;
        if (skip > 0)
        {
            skip--;
            continue;
        }
        ArrayGetArray(g_aBans, i, g_Rec);
        FormatLeft(expire, left, charsmax(left));
        console_print(id, "#%-5d %-20.20s %-22.22s %-15s %-10s %s%s", g_Rec[br_Id], g_Rec[br_Name], g_Rec[br_Auth],
            g_Rec[br_Ip], left, g_Rec[br_Parent] ? "[link] " : "", g_Rec[br_Reason]);
        shown++;
    }
    return PLUGIN_HANDLED;
}
public cmd_Info(id, level, cid)
{
    if (!cmd_access(id, level, cid, 2))
        return PLUGIN_HANDLED;
    new arg[16];
    read_argv(1, arg, charsmax(arg));
    new banId = str_to_num(arg);
    if (banId <= 0 || FindBanIdx(banId) < 0)
    {
        console_print(id, "[ACB] ban #%s not found", arg);
        return PLUGIN_HANDLED;
    }
    new date[32], left[32], item[96], k[32], v[VAL_LEN + 4], pos = 0;
    format_time(date, charsmax(date), "%Y-%m-%d %H:%M", g_Rec[br_Created]);
    FormatLeft(g_Rec[br_Expire], left, charsmax(left));
    console_print(id, "[ACB] ban #%d, %s, %s, by %s, linked to #%d", g_Rec[br_Id], date, left, g_Rec[br_Admin], g_Rec[br_Parent]);
    console_print(id, "  reason : %s", g_Rec[br_Reason]);
    console_print(id, "  nick   : %s", g_Rec[br_Name]);
    console_print(id, "  authid : %s", g_Rec[br_Auth]);
    console_print(id, "  ip     : %s", g_Rec[br_Ip]);
    console_print(id, "  fp hash: %s", g_Rec[br_Hash]);
    while (NextItem(g_Rec[br_Match], pos, SEP_ITEM, item, charsmax(item)))
    {
        SplitKV(item, k, charsmax(k), v, charsmax(v));
        console_print(id, "  setinfo %s = <hash %s>", k, v);
    }
    new path[192], num[16];
    BanFilePath(path, charsmax(path));
    new f = fopen(path, "rt");
    if (!f)
        return PLUGIN_HANDLED;
    while (!feof(f))
    {
        g_szLine[0] = 0;
        fgets(f, g_szLine, charsmax(g_szLine));
        GetField(g_szLine, 0, SEP_FIELD, num, charsmax(num));
        if (str_to_num(num) != banId)
            continue;
        new l = strlen(g_szLine);
        while (l > 0 && (g_szLine[l - 1] == 10 || g_szLine[l - 1] == 13))
            g_szLine[--l] = 0;
        GetField(g_szLine, 11, SEP_FIELD, g_szLine2, charsmax(g_szLine2));
        pos = 0;
        while (NextItem(g_szLine2, pos, SEP_ITEM, item, charsmax(item)))
        {
            SplitKV(item, k, charsmax(k), v, charsmax(v));
            console_print(id, "  %-24s = %s", k, v);
        }
        break;
    }
    fclose(f);
    return PLUGIN_HANDLED;
}
public cmd_Fp(id, level, cid)
{
    if (!cmd_access(id, level, cid, 2))
        return PLUGIN_HANDLED;
    new arg[32];
    read_argv(1, arg, charsmax(arg));
    new target = cmd_target(id, arg, CMDTARGET_ALLOW_SELF | CMDTARGET_NO_BOTS);
    if (!target)
        return PLUGIN_HANDLED;
    if (!g_bInfo[target])
        CollectInfo(target);
    UpdateFpHash(target);
    new answered = 0;
    for (new c = 0; c < g_iCompCount; c++)
    {
        if (g_iCompHash[target][c])
            answered++;
    }
    console_print(id, "[ACB] %s <%s> <%s>", g_szName[target], g_szAuth[target], g_szIp[target]);
    console_print(id, "  fingerprint %s, %d/%d parts, %d rare, queries %s, matched ban #%d, IP ban #%d",
        g_szFpHash[target], answered, g_iCompCount, g_iRareOwn[target],
        g_bPcDone[target] ? "done" : (g_bPcStarted[target] ? "running" : "not started"),
        g_iMatchId[target], g_iIpBanId[target]);
    for (new k = 0; k < g_iMatchCount; k++)
        console_print(id, "  setinfo %-16s %s", g_szMatchKey[k],
            g_szMatchRaw[target][k][0] ? (MatchUsable(g_szMatchRaw[target][k]) ? "<set>" : "<set, ignored>") : "<empty>");
    for (new c = 0; c < g_iCompCount; c++)
    {
        if (g_iCompHash[target][c])
            console_print(id, "  %-24s = %s%s", g_szComp[c], g_szCompVal[target][c], g_bCompRare[target][c] ? "  *" : "");
        else
            console_print(id, "  %-24s = ?", g_szComp[c]);
    }
    console_print(id, "  (* = rare value, counts for the fingerprint / редкое значение, идёт в отпечаток)");
    return PLUGIN_HANDLED;
}
public cmd_Reload(id, level, cid)
{
    if (!cmd_access(id, level, cid, 1))
        return PLUGIN_HANDLED;
    LoadLists();
    LoadBans();
    for (new p = 1; p < MAXP; p++)
    {
        if (!is_user_connected(p) || g_bIgnore[p] || g_bPending[p])
            continue;
        ResetPc(p);
        g_bEnforced[p] = false;
        g_iMatchId[p]  = 0;
        CollectInfo(p);
        CheckIp(p);
        new why[96];
        new idx = CheckStrong(p, why, charsmax(why));
        if (idx >= 0)
            Enforce(p, idx, why);
        else
            set_task(get_pcvar_float(g_pcQueryStart) + float(p) * 0.5, "task_StartQueries", TASK_QUERY + p);
    }
    console_print(id, "[ACB] reloaded: %d parts (%d cvar queries), %d setinfo match keys, %d bans",
        g_iCompCount, g_iCvarComps, g_iMatchCount, ArraySize(g_aBans));
    return PLUGIN_HANDLED;
}
