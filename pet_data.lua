-- pet_data.lua: fixed game data PetHUD uses. Ids come from Windower's resources
-- (github.com/Windower/Resources), checked 2026-12-17.

local D = {}

-- Action message ids ------------------------------------------------------------------------

-- "<target> is <status>", "gains / receives the effect of <status>": action.param is the buff id.
D.GAIN = {}
for _, m in ipairs({82, 127, 141, 186, 194, 203, 205, 230, 236, 237, 242, 243, 266, 268, 270,
                    271, 277, 278, 279, 280, 319, 320, 375, 412, 645, 754, 755}) do D.GAIN[m] = true end

-- "Additional effect: <status>": add_effect_param is the buff id.
D.ADD_GAIN = {[160] = true, [164] = true, [166] = true}

-- 0x029 "<target> is no longer <status>" / "<status> effect wears off": param 1 is the buff id.
D.WEAR = {[64] = true, [204] = true, [206] = true, [321] = true, [322] = true, [341] = true,
          [342] = true, [343] = true, [344] = true, [350] = true, [351] = true, [378] = true,
          [453] = true, [531] = true}

-- "<target> falls to the ground" and friends.
D.DEATH = {[6] = true, [20] = true, [97] = true, [113] = true, [406] = true, [605] = true, [646] = true}

-- Messages whose param is damage dealt / HP restored (for the "last action" line).
D.DAMAGE = {}
for _, m in ipairs({1, 2, 67, 77, 110, 157, 185, 187, 196, 197, 227, 252, 264, 265, 274, 317,
                    352, 353, 379, 413, 522, 576, 577, 647, 648, 650}) do D.DAMAGE[m] = true end
D.HEAL = {}
for _, m in ipairs({7, 24, 102, 103, 238, 263, 306, 318, 367}) do D.HEAL[m] = true end
D.MISS = {}
for _, m in ipairs({15, 85, 106, 158, 188, 189, 245, 282, 283, 284, 324, 354, 592, 653, 654,
                    655, 656}) do D.MISS[m] = true end

-- Action categories
D.CAT = {melee = 1, ranged = 2, ws = 3, spell = 4, item = 5, ja = 6, ws_start = 7, cast_start = 8,
         item_start = 9, mob_tp = 11, ranged_start = 12, pet_tp = 13}
D.INTERRUPTED = 28787

-- Pets --------------------------------------------------------------------------------------

D.AVATARS = {}
for _, n in ipairs({'Carbuncle', 'Fenrir', 'Ifrit', 'Titan', 'Leviathan', 'Garuda', 'Shiva',
                    'Ramuh', 'Diabolos', 'Alexander', 'Odin', 'Atomos', 'Cait Sith', 'Siren',
                    'Fire Spirit', 'Ice Spirit', 'Air Spirit', 'Earth Spirit', 'Thunder Spirit',
                    'Water Spirit', 'Light Spirit', 'Dark Spirit'}) do D.AVATARS[n] = true end

D.KIND_LABEL = {automaton = 'Automaton', avatar = 'Avatar', wyvern = 'Wyvern', luopan = 'Luopan',
                beast = 'Beast'}

-- PUP: 0x044 head byte 1-6 and frame byte 0x20-0x23 are item ids minus 8192.
D.HEADS = {[8193] = 'Harlequin', [8194] = 'Valoredge', [8195] = 'Sharpshot', [8196] = 'Stormwaker',
           [8197] = 'Soulsoother', [8198] = 'Spiritreaver'}
D.FRAMES = {[8224] = 'Harlequin', [8225] = 'Valoredge', [8226] = 'Sharpshot', [8227] = 'Stormwaker'}
D.OIL = {[18731] = true, [18732] = true, [18733] = true, [19185] = true}  -- Automaton Oil, +1, +2, +3
D.HEATSINK = 8610

-- Maneuver buffs 300-307, in this element order. Overload is buff 299.
D.ELEMENTS = {'fire', 'ice', 'wind', 'earth', 'thunder', 'water', 'light', 'dark'}
D.ELEMENT_LABEL = {fire = 'Fire', ice = 'Ice', wind = 'Wind', earth = 'Earth', thunder = 'Thndr',
                   water = 'Water', light = 'Light', dark = 'Dark'}
D.MANEUVER_BUFF = {[300] = 'fire', [301] = 'ice', [302] = 'wind', [303] = 'earth', [304] = 'thunder',
                   [305] = 'water', [306] = 'light', [307] = 'dark'}
D.OVERLOAD = 299

-- Player job abilities that change the automaton's burden (autocontrol's burden.lua).
D.BURDEN_ACTIONS = {[136] = 'activate', [139] = 'deactivate', [141] = 'fire', [142] = 'ice',
                    [143] = 'wind', [144] = 'earth', [145] = 'thunder', [146] = 'water',
                    [147] = 'light', [148] = 'dark', [309] = 'cooldown', [310] = 'activate'}

-- Gear that raises the overload threshold (autocontrol's burden.lua).
D.THRESHOLD_GEAR = {
    [11101] = 40, [11201] = 20, [14930] = 5, [15030] = 5, [16281] = 5, [16282] = 5, [20520] = 40,
    [26263] = 10, [26932] = 40, [26933] = 40, [27960] = 5, [27981] = 5, [28634] = 5,
}

-- Recast cells shown for each job by default. "Label=Ability name", or just the name.
D.DEFAULT_RECASTS = {
    BST = 'Ready,Reward,Call=Call Beast,Loyalty=Bestial Loyalty,Spur,Run Wild,Killer=Killer Instinct,Snarl',
    DRG = 'Link=Spirit Link,Wing=Steady Wing,Restore=Restoring Breath,Smite=Smiting Breath,Bond=Spirit Bond',
    SMN = 'Rage=Blood Pact: Rage,Ward=Blood Pact: Ward,Apogee,Cede=Mana Cede,Favor=Avatar\'s Favor,Siphon=Elemental Siphon',
    PUP = 'Repair,Maint=Maintenance,Maneuver=Fire Maneuver,Activate,Deus=Deus Ex Automata,Cooldown,Reversal=Role Reversal,Switch=Tactical Switch',
    GEO = 'Circle=Full Circle,Ecliptic=Ecliptic Attrition,Cycle=Life Cycle,Radial=Radial Arcana,Halation=Mending Halation,Entrust',
}
D.PET_JOBS = {BST = true, DRG = true, SMN = true, PUP = true, GEO = true}

-- Abilities with charges: recast id -> max charges. Sic and Ready share recast 102.
D.CHARGES = {[102] = 3}
-- Ready's own recast id in the resources is 255, but the game keeps its charges on 102.
D.RECAST_ALIAS = {[255] = 102}

-- Short tags for common status effects (others are made from the name).
D.TAGS = {
    [2] = 'Sleep', [3] = 'Poison', [4] = 'Para', [5] = 'Blind', [6] = 'Silence', [7] = 'Petri',
    [8] = 'Disease', [9] = 'Curse', [10] = 'Stun', [11] = 'Bind', [12] = 'Weight', [13] = 'Slow',
    [14] = 'Charm', [15] = 'Doom', [16] = 'Amnesia', [17] = 'Charm', [19] = 'Sleep', [20] = 'Curse',
    [21] = 'Addle', [28] = 'Terror', [29] = 'Mute', [31] = 'Plague', [33] = 'Haste', [34] = 'Spikes',
    [35] = 'Spikes', [36] = 'Blink', [37] = 'Stoneskin', [39] = 'Aquaveil', [40] = 'Protect',
    [41] = 'Shell', [42] = 'Regen', [43] = 'Refresh', [56] = 'Berserk', [57] = 'Defender',
    [58] = 'Aggressor', [91] = 'Atk+', [92] = 'Eva+', [93] = 'Def+', [116] = 'Phalanx',
    [128] = 'Burn', [129] = 'Frost', [130] = 'Choke', [131] = 'Rasp', [132] = 'Shock',
    [133] = 'Drown', [134] = 'Dia', [135] = 'Bio', [136] = 'STR-', [137] = 'DEX-', [138] = 'VIT-',
    [139] = 'AGI-', [140] = 'INT-', [141] = 'MND-', [142] = 'CHR-', [144] = 'HP-', [145] = 'MP-',
    [146] = 'Acc-', [147] = 'Atk-', [148] = 'Eva-', [149] = 'Def-', [156] = 'Flash',
    [167] = 'MDef-', [168] = 'TP-', [174] = 'MAcc-', [175] = 'MAtk-', [192] = 'Requiem',
    [193] = 'Lullaby', [194] = 'Elegy', [223] = 'Nocturne', [404] = 'MEva-', [540] = 'Poison',
    [567] = 'Weight', [572] = 'Avoid-',
}

return D
