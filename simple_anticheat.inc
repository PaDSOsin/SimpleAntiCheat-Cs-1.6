/*
 * Simple AntiCheat - API for sub-plugins
 * Simple AntiCheat - API для саб-плагинов
 *
 * simple_anticheat.amxx (1.5.2+) registers the library "simple_anticheat".
 * simple_anticheat.amxx (1.5.2+) регистрирует библиотеку "simple_anticheat".
 *
 * simple_anticheat_ban.amxx registers the library "simple_anticheat_ban"
 * and the natives below.
 * simple_anticheat_ban.amxx регистрирует библиотеку "simple_anticheat_ban"
 * и нативы ниже.
 */

#if defined _simple_anticheat_included
    #endinput
#endif
#define _simple_anticheat_included

#pragma reqlib simple_anticheat_ban
#if !defined AMXMODX_NOAUTOLOAD
    #pragma loadlib simple_anticheat_ban
#endif

/**
 * Called by Simple AntiCheat right before it kicks / bans a player.
 * Вызывается античитом прямо перед киком / баном игрока.
 *
 * @param id        Player index / индекс игрока
 * @param flag      Detection number, the N of "Detect #N" / номер детекта
 * @param reason    Kick / ban reason, e.g. "Detect #4 (SPEED: ...)"
 *                  Причина кика / бана
 * @param ban       true = ac_punish 2 (ban), false = kick
 *                  true = ac_punish 2 (бан), false = кик
 *
 * @return          PLUGIN_HANDLED - this plugin punishes the player itself,
 *                  the anticheat does not kick / ban.
 *                  PLUGIN_HANDLED - плагин сам наказывает игрока, античит
 *                  не кикает и не банит.
 *                  PLUGIN_CONTINUE - the anticheat punishes as usual.
 *                  PLUGIN_CONTINUE - античит наказывает как обычно.
 */
forward sac_on_punish(id, flag, const reason[], bool:ban);

/**
 * Bans a connected player by fingerprint (all collected data).
 * Банит подключённого игрока по отпечатку (все собранные данные).
 *
 * @param id        Player index / индекс игрока
 * @param minutes   0 = permanent, -1 = acb_ban_time / 0 = навсегда,
 *                  -1 = значение acb_ban_time
 * @param reason    Ban reason / причина бана
 * @param admin     Who banned, shown in the ban list / кто забанил
 *
 * @return          true when the ban was queued / true, если бан поставлен
 */
native bool:sac_fp_ban(id, minutes = -1, const reason[] = "", const admin[] = "API");

/**
 * Returns the ban id the player matched, 0 = no match (yet).
 * Возвращает номер бана, с которым совпал игрок, 0 = совпадений нет (пока).
 */
native sac_fp_get_match(id);
