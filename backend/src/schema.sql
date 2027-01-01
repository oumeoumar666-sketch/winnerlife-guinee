-- Schéma WinnerLife — échecs en ligne et tournois 32 joueurs.
-- Compatible PostgreSQL (Render Postgres, Supabase, Neon, VPS…).
--
-- Les montants sont en francs guinéens (GNF), en entiers : aucune devise
-- n'a de sous-unité en GNF, donc jamais de flottant dans les calculs.

-- Un compte peut être ouvert par e-mail (connexion sans SMS) ou par
-- téléphone (ancienne connexion SMS, conservée). Le numéro Mobile Money
-- utilisé pour les dépôts/retraits est collecté dans le dossier KYC.
create table if not exists users (
  id           text primary key,
  phone        text unique,
  email        text,
  display_name text not null,
  auth_token   text unique,
  firebase_uid text,
  created_at   timestamptz not null default now()
);

-- Migration douce des bases existantes : le téléphone n'est plus obligatoire
-- et l'e-mail devient l'identifiant de connexion principal.
alter table users alter column phone drop not null;
alter table users add column if not exists email text;
alter table users add column if not exists firebase_uid text;
-- Fin de validité de la session (renouvelée à chaque connexion, 30 jours).
alter table users add column if not exists auth_expires_at timestamptz;
create unique index if not exists users_email_unique on users (email);

-- Un compte Firebase ne peut être relié qu'à un seul joueur WinnerLife.
-- L'index est partiel : les comptes OTP/SMS existants gardent firebase_uid NULL.
create unique index if not exists users_firebase_uid_unique
  on users (firebase_uid) where firebase_uid is not null;

create table if not exists wallets (
  user_id      text primary key references users(id) on delete cascade,
  balance_gnf  bigint not null default 0 check (balance_gnf >= 0),
  updated_at   timestamptz not null default now()
);

-- Blocage administratif d'un compte. La ligne existe tant que le compte est
-- bloqué ; la suppression de la ligne le réactive. L'historique des mouvements
-- reste intact, seul l'accès au compte est suspendu.
create table if not exists player_blocks (
  user_id      text primary key references users(id) on delete cascade,
  reason       text,
  blocked_at   timestamptz not null default now()
);

-- Journal des mouvements. Chaque modification de solde a sa ligne ici :
-- le solde est un cache, le journal est la vérité comptable.
create table if not exists transactions (
  id              text primary key,
  user_id         text not null references users(id),
  kind            text not null,
  amount_gnf      bigint not null,          -- positif = crédit, négatif = débit
  status          text not null,            -- pending | completed | cancelled
  operator        text,
  phone_number    text,
  reference       text,
  idempotency_key text,
  created_at      timestamptz not null default now(),
  settled_at      timestamptz,
  -- Clé d'idempotence : rejouer une requête ne doit jamais débiter deux fois.
  -- En PostgreSQL, plusieurs NULL restent autorisés dans une contrainte unique.
  constraint transactions_idempotency unique (user_id, idempotency_key)
);

create index if not exists transactions_user_idx
  on transactions (user_id, created_at desc);

-- Un identifiant de transaction Mobile Money ne peut servir qu'à un seul
-- dépôt. L'index est partiel : les autres mouvements (pari, tournoi) peuvent
-- réutiliser leur propre référence interne.
create unique index if not exists transactions_deposit_reference_unique
  on transactions (reference)
  where kind = 'deposit' and reference is not null;

-- Paris de casino. La ligne `transactions` garde le
-- mouvement net du portefeuille ; cette table garde le détail du tirage et la
-- clé d'idempotence pour rejouer une réponse sans jamais redébiter.
-- Pour Mines, la manche est créée avec `details.status = 'active'` (mise
-- débitée), puis mise à jour à chaque case révélée ; l'encaissement crédite le
-- gain et passe le statut à `won` (ou `lost` si une mine est touchée).
create table if not exists casino_bets (
  id                text primary key,
  user_id           text not null references users(id) on delete cascade,
  game              text not null,           -- roulette | slots | mines | plinko | wheel | penalty
  stake_gnf         bigint not null check (stake_gnf > 0),
  payout_gnf        bigint not null default 0 check (payout_gnf >= 0),
  net_gnf           bigint not null,
  balance_after_gnf bigint not null check (balance_after_gnf >= 0),
  details           jsonb not null,
  transaction_id    text references transactions(id),
  idempotency_key   text not null,
  created_at        timestamptz not null default now(),
  constraint casino_bets_idempotency unique (user_id, idempotency_key)
);

create index if not exists casino_bets_user_idx
  on casino_bets (user_id, created_at desc);

-- Aviator : chaque manche publie l'empreinte de sa graine avant le vol et la
-- graine elle-même après le crash. Les paris gardent la mise débitée, le
-- multiplicateur d'encaissement et le gain crédité.
create table if not exists aviator_rounds (
  id                 text primary key,
  seed               text not null,
  seed_hash          text not null,
  crash_cents        int not null check (crash_cents >= 100),
  status             text not null default 'waiting', -- waiting | flying | crashed | interrupted
  waiting_started_at timestamptz not null,
  flight_started_at  timestamptz,
  crashed_at         timestamptz,
  created_at         timestamptz not null default now()
);

create index if not exists aviator_rounds_created_idx
  on aviator_rounds (created_at desc);

create table if not exists aviator_bets (
  id                    text primary key,
  round_id              text not null,
  user_id               text not null references users(id) on delete cascade,
  stake_gnf             bigint not null check (stake_gnf > 0),
  auto_cashout_cents    int,
  status                text not null default 'pending', -- pending | won | lost | refunded
  cashout_cents         int,
  payout_gnf            bigint not null default 0 check (payout_gnf >= 0),
  net_gnf               bigint not null default 0,
  balance_after_gnf     bigint not null default 0 check (balance_after_gnf >= 0),
  transaction_id        text references transactions(id),
  payout_transaction_id text references transactions(id),
  idempotency_key       text not null,
  created_at            timestamptz not null default now(),
  settled_at            timestamptz,
  constraint aviator_bets_idempotency unique (user_id, idempotency_key),
  constraint aviator_bets_one_per_round unique (round_id, user_id)
);

create index if not exists aviator_bets_user_idx
  on aviator_bets (user_id, created_at desc);

create index if not exists aviator_bets_round_idx
  on aviator_bets (round_id, status);

-- Jackpot progressif gagné lors d'une mise Aviator (même information que
-- dans `details` pour les autres jeux de casino).
alter table aviator_bets add column if not exists jackpot jsonb;

create table if not exists tournaments (
  id              text primary key,
  name            text not null,
  game            text not null default 'chess',
  format          text not null default 'swiss',
  entry_fee_gnf   bigint not null default 0,
  max_players     int not null default 32,
  rounds          int not null default 5,
  move_time_ms    int not null default 60000,
  status          text not null default 'open', -- open | running | finished | cancelled
  prize_pool_gnf  bigint not null default 0,
  starts_at       timestamptz,
  created_at      timestamptz not null default now()
);

create table if not exists tournament_entries (
  id                  text primary key,
  tournament_id       text not null references tournaments(id) on delete cascade,
  user_id             text not null references users(id),
  paid_transaction_id text references transactions(id),
  seed                int,
  created_at          timestamptz not null default now(),
  constraint tournament_entries_unique unique (tournament_id, user_id)
);

-- Parties terminées, archivées par le serveur (jamais par le client).
-- `state` garde la partie complète (coups légaux, historique, moteur) : c'est
-- la pièce à conviction en cas de litige sur un résultat ou un prix.
create table if not exists games (
  id            text primary key,
  game          text not null default 'chess',
  white_user_id text,
  black_user_id text,
  result_status text not null,          -- whiteWins | blackWins | draw
  result_reason text not null,          -- timeout | resignation | noMoves…
  winner        text,                   -- white | black | null (nulle)
  move_count    int not null default 0,
  started_at    timestamptz,
  finished_at   timestamptz,
  state         jsonb not null,
  created_at    timestamptz not null default now()
);

create index if not exists games_white_idx on games (white_user_id, finished_at desc);
create index if not exists games_black_idx on games (black_user_id, finished_at desc);

-- Dossiers de vérification d'identité (KYC). Un utilisateur peut soumettre un
-- nouveau dossier après un refus ; l'historique complet est conservé.
-- La pièce justificative est stockée en base64 (photo ou PDF, 4 Mo maximum)
-- pour rester portable entre Render, Supabase et un VPS, sans dépendre d'un
-- stockage objet externe. Elle n'est jamais renvoyée au joueur.
create table if not exists kyc_submissions (
  id                text primary key,
  user_id           text not null references users(id) on delete cascade,
  phone             text,             -- numéro Mobile Money pour les retraits
  full_name         text not null,
  date_of_birth     date not null,
  id_type           text not null, -- national_id | passport | driving_license | consular_card
  id_number_hash    text not null, -- empreinte SHA-256, jamais le numéro en clair
  id_number_last4   text not null,
  document_mime     text not null,
  document_data     text not null,
  status            text not null default 'pending', -- pending | verified | rejected
  rejection_reason  text,
  submitted_at      timestamptz not null default now(),
  reviewed_at       timestamptz
);

-- Migration douce : le numéro Mobile Money est désormais saisi au KYC.
alter table kyc_submissions add column if not exists phone text;

create index if not exists kyc_submissions_user_idx
  on kyc_submissions (user_id, submitted_at desc);

create index if not exists kyc_submissions_status_idx
  on kyc_submissions (status, submitted_at);

create table if not exists login_codes (
  id          text primary key,
  phone       text,
  email       text,
  code_hash   text not null,
  expires_at  timestamptz not null,
  consumed_at timestamptz,
  created_at  timestamptz not null default now()
);

-- Migration douce : un code peut viser un téléphone (SMS) ou un e-mail.
alter table login_codes alter column phone drop not null;
alter table login_codes add column if not exists email text;
-- Nombre de codes faux saisis pour ce code (verrouillage à 5).
alter table login_codes add column if not exists attempts int not null default 0;

create index if not exists login_codes_phone_idx
  on login_codes (phone, created_at desc);

create index if not exists login_codes_email_idx
  on login_codes (email, created_at desc);

-- Connexion / inscription par téléphone via Sakitoo SMS.
-- Le code OTP est généré et vérifié par Sakitoo : aucune empreinte de code
-- n'est stockée ici. La ligne garde le défi interne (`id` renvoyé au client)
-- et l'identifiant Sakitoo (`provider_otp_id`), qui ne quitte jamais le serveur.
-- `purpose` : login (connexion ou création automatique) | link_phone (ajout ou
-- changement du numéro d'un compte déjà connecté, `user_id` renseigné).
create table if not exists phone_otps (
  id              text primary key,
  user_id         text references users(id) on delete cascade,
  purpose         text not null,
  phone           text not null,
  provider        text not null default 'sakitoo',
  provider_otp_id text not null,
  expires_at      timestamptz not null,
  consumed_at     timestamptz,
  created_at      timestamptz not null default now()
);

create index if not exists phone_otps_phone_idx
  on phone_otps (phone, created_at desc);

create index if not exists phone_otps_user_idx
  on phone_otps (user_id, created_at desc);

-- Codes de vérification pour rattacher une adresse e-mail à un compte
-- (compte créé par téléphone) ou en changer. Table séparée de `login_codes` :
-- un code de liaison ne doit jamais pouvoir ouvrir une session de connexion.
create table if not exists email_link_codes (
  id          text primary key,
  user_id     text not null references users(id) on delete cascade,
  email       text not null,
  code_hash   text not null,
  expires_at  timestamptz not null,
  consumed_at timestamptz,
  created_at  timestamptz not null default now()
);

-- Nombre de codes faux saisis pour ce code de liaison (verrouillage à 5).
alter table email_link_codes add column if not exists attempts int not null default 0;

create index if not exists email_link_codes_user_idx
  on email_link_codes (user_id, created_at desc);

create index if not exists email_link_codes_email_idx
  on email_link_codes (email, created_at desc);

-- Journal d'audit des actions d'administration. Il est en ajout seul :
-- aucune route ne le modifie ni ne le supprime. `details` garde une trace
-- utile (montants, motif, identifiants) sans jamais stocker le jeton admin.
create table if not exists admin_audit_log (
  id           text primary key,
  actor        text not null,
  action       text not null,
  target_type  text,
  target_id    text,
  method       text not null,
  path         text not null,
  status_code  int not null,
  details      jsonb,
  ip           text,
  user_agent   text,
  created_at   timestamptz not null default now()
);

create index if not exists admin_audit_created_idx
  on admin_audit_log (created_at desc);

create index if not exists admin_audit_action_idx
  on admin_audit_log (action, created_at desc);

create index if not exists admin_audit_target_idx
  on admin_audit_log (target_type, target_id, created_at desc);

-- Paris sportifs : matchs et cotes saisis manuellement par l'administration
-- ou importés par le service IA autonome (source publique ESPN, `source` +
-- `external_id`). `sport` vaut football (défaut), basketball ou
-- american_football. Les marchés sont activables par match : 1X2 (deux
-- issues sans nul en basket / football américain), double chance et remis à
-- zéro (football), handicap (ligne signée du point de vue du domicile) et
-- total de buts ou de points. Cotes, lignes et libellés sont figés sur chaque
-- pari au moment de la mise. Les cotes sont stockées en millièmes entiers
-- (1,85 → 1850) pour des gains sans flottant. Le score « live » (score
-- courant, minute, période) est indicatif : seuls le score final et le statut
-- réglé déterminent les gains.
create table if not exists football_matches (
  id                      text primary key,
  sport                   text not null default 'football',
  home_team               text not null,
  away_team               text not null,
  home_team_logo          text,
  away_team_logo          text,
  competition             text,
  starts_at               timestamptz not null,
  status                  text not null default 'open', -- open | closed | live | settled | cancelled
  match_result_enabled    boolean not null default true,
  double_chance_enabled   boolean not null default true,
  totals_enabled          boolean not null default true,
  handicap_enabled        boolean not null default false,
  draw_no_bet_enabled     boolean not null default false,
  totals_line_milli       int not null default 2500,
  handicap_line_milli     int,
  home_odds_milli         int,
  draw_odds_milli         int,
  away_odds_milli         int,
  home_or_draw_odds_milli int,
  home_or_away_odds_milli int,
  draw_or_away_odds_milli int,
  over_odds_milli         int,
  under_odds_milli        int,
  handicap_home_odds_milli int,
  handicap_away_odds_milli int,
  draw_no_bet_home_odds_milli int,
  btts_enabled            boolean not null default false,
  odd_even_enabled        boolean not null default false,
  first_half_result_enabled boolean not null default false,
  goals_bands_enabled     boolean not null default false,
  btts_yes_odds_milli     int,
  btts_no_odds_milli      int,
  odd_odds_milli          int,
  even_odds_milli         int,
  first_half_home_odds_milli int,
  first_half_draw_odds_milli int,
  first_half_away_odds_milli int,
  goals_0to1_odds_milli   int,
  goals_2to3_odds_milli   int,
  goals_4plus_odds_milli  int,
  live_betting_enabled    boolean not null default false,
  cashout_enabled         boolean not null default true,
  home_goals              int,
  away_goals              int,
  half_time_home_goals    int,
  half_time_away_goals    int,
  cancel_reason           text,
  source                  text,
  external_id             text,
  ai_managed              boolean not null default false,
  live_home_goals         int,
  live_away_goals         int,
  live_minute             int,
  live_period             text,
  live_updated_at         timestamptz,
  closed_at               timestamptz,
  settled_at              timestamptz,
  cancelled_at            timestamptz,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now()
);

-- Migration des bases existantes (idempotente).
alter table football_matches add column if not exists source text;
alter table football_matches add column if not exists external_id text;
alter table football_matches
  add column if not exists ai_managed boolean not null default false;
alter table football_matches add column if not exists live_home_goals int;
alter table football_matches add column if not exists live_away_goals int;
alter table football_matches add column if not exists live_minute int;
alter table football_matches add column if not exists live_period text;
alter table football_matches add column if not exists live_updated_at timestamptz;
alter table football_matches
  add column if not exists sport text not null default 'football';
alter table football_matches
  add column if not exists handicap_enabled boolean not null default false;
alter table football_matches
  add column if not exists draw_no_bet_enabled boolean not null default false;
alter table football_matches add column if not exists handicap_line_milli int;
alter table football_matches add column if not exists handicap_home_odds_milli int;
alter table football_matches add column if not exists handicap_away_odds_milli int;
alter table football_matches add column if not exists draw_no_bet_home_odds_milli int;
alter table football_matches add column if not exists draw_no_bet_away_odds_milli int;
alter table football_matches add column if not exists home_team_logo text;
alter table football_matches add column if not exists away_team_logo text;
alter table football_matches
  add column if not exists btts_enabled boolean not null default false;
alter table football_matches
  add column if not exists odd_even_enabled boolean not null default false;
alter table football_matches
  add column if not exists first_half_result_enabled boolean not null default false;
alter table football_matches
  add column if not exists goals_bands_enabled boolean not null default false;
alter table football_matches add column if not exists btts_yes_odds_milli int;
alter table football_matches add column if not exists btts_no_odds_milli int;
alter table football_matches add column if not exists odd_odds_milli int;
alter table football_matches add column if not exists even_odds_milli int;
alter table football_matches add column if not exists first_half_home_odds_milli int;
alter table football_matches add column if not exists first_half_draw_odds_milli int;
alter table football_matches add column if not exists first_half_away_odds_milli int;
alter table football_matches add column if not exists goals_0to1_odds_milli int;
alter table football_matches add column if not exists goals_2to3_odds_milli int;
alter table football_matches add column if not exists goals_4plus_odds_milli int;
alter table football_matches
  add column if not exists live_betting_enabled boolean not null default false;
alter table football_matches
  add column if not exists cashout_enabled boolean not null default true;
alter table football_matches add column if not exists half_time_home_goals int;
alter table football_matches add column if not exists half_time_away_goals int;

create index if not exists football_matches_status_idx
  on football_matches (status, starts_at);

-- Un match importé est unique par (source, identifiant externe). Les matchs
-- saisis manuellement ont source et external_id nuls (plusieurs NULL admis).
create unique index if not exists football_matches_external_idx
  on football_matches (source, external_id);

create table if not exists football_bets (
  id                    text primary key,
  match_id              text not null references football_matches(id) on delete cascade,
  user_id               text not null references users(id) on delete cascade,
  market                text not null, -- matchResult | doubleChance | totals | handicap | drawNoBet
  selection             text not null,
  selection_label       text not null,
  odds_milli            int not null check (odds_milli >= 1010),
  line_milli            int,
  stake_gnf             bigint not null check (stake_gnf > 0),
  status                text not null default 'pending', -- pending | won | lost | refunded | cashed_out
  payout_gnf            bigint not null default 0 check (payout_gnf >= 0),
  net_gnf               bigint not null default 0,
  balance_after_gnf     bigint not null default 0 check (balance_after_gnf >= 0),
  is_live               boolean not null default false,
  transaction_id        text references transactions(id),
  payout_transaction_id text references transactions(id),
  idempotency_key       text not null,
  created_at            timestamptz not null default now(),
  settled_at            timestamptz,
  constraint football_bets_idempotency unique (user_id, idempotency_key)
);

alter table football_bets
  add column if not exists is_live boolean not null default false;

create index if not exists football_bets_user_idx
  on football_bets (user_id, created_at desc);

create index if not exists football_bets_match_idx
  on football_bets (match_id, status);

-- Paris combinés : une mise unique pour 2 à 8 sélections sur des matchs
-- différents. Chaque sélection (jambe) fige sa cote, sa ligne et son libellé.
-- Le combiné est gagné si toutes les jambes gagnent (une jambe annulée compte
-- comme cote 1,00) ; il est perdu dès qu'une jambe perd. Si toutes les jambes
-- sont annulées, la mise est remboursée.
create table if not exists football_combo_bets (
  id                    text primary key,
  user_id               text not null references users(id) on delete cascade,
  selection_label       text not null,
  -- Cote courante : cote initiale >= 1,01 ; recalculée sans les jambes
  -- annulées et ramenée à 1,00 (1000) si toutes les jambes sont annulées.
  odds_milli            int not null check (odds_milli >= 1000),
  stake_gnf             bigint not null check (stake_gnf > 0),
  status                text not null default 'pending', -- pending | won | lost | refunded | cashed_out
  payout_gnf            bigint not null default 0 check (payout_gnf >= 0),
  net_gnf               bigint not null default 0,
  balance_after_gnf     bigint not null default 0 check (balance_after_gnf >= 0),
  is_live               boolean not null default false,
  transaction_id        text references transactions(id),
  payout_transaction_id text references transactions(id),
  idempotency_key       text not null,
  created_at            timestamptz not null default now(),
  settled_at            timestamptz,
  settled_by_match_id   text,
  constraint football_combo_bets_idempotency unique (user_id, idempotency_key)
);

alter table football_combo_bets
  add column if not exists is_live boolean not null default false;

create index if not exists football_combo_bets_user_idx
  on football_combo_bets (user_id, created_at desc);

create index if not exists football_combo_bets_settled_idx
  on football_combo_bets (settled_by_match_id);

create table if not exists football_combo_legs (
  id              text primary key,
  combo_bet_id    text not null references football_combo_bets(id) on delete cascade,
  match_id        text not null references football_matches(id) on delete cascade,
  position        int not null,
  market          text not null, -- matchResult | doubleChance | totals | handicap | drawNoBet
  selection       text not null,
  selection_label text not null,
  odds_milli      int not null check (odds_milli >= 1010),
  line_milli      int,
  status          text not null default 'pending', -- pending | won | lost | void
  settled_at      timestamptz,
  constraint football_combo_legs_match_unique unique (combo_bet_id, match_id),
  constraint football_combo_legs_position_unique unique (combo_bet_id, position)
);

create index if not exists football_combo_legs_match_idx
  on football_combo_legs (match_id, status);

-- Codes promo : créés par l'administration, chaque joueur ne peut en
-- utiliser qu'un seul par code (contrainte unique sur le couple). Le crédit
-- correspondant est tracé dans `transactions` (kind = 'promo_code').
-- Le bonus d'inscription est tracé avec la clé d'idempotence 'signup_bonus'
-- et la clé métier `kind = 'signup_bonus'`.
create table if not exists promo_codes (
  code              text primary key,
  amount_gnf        bigint not null check (amount_gnf > 0),
  max_redemptions   int check (max_redemptions is null or max_redemptions > 0),
  redemption_count  int not null default 0 check (redemption_count >= 0),
  active            boolean not null default true,
  expires_at        timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create table if not exists promo_redemptions (
  id              text primary key,
  code            text not null references promo_codes(code) on delete cascade,
  user_id         text not null references users(id) on delete cascade,
  amount_gnf      bigint not null check (amount_gnf > 0),
  transaction_id  text references transactions(id),
  created_at      timestamptz not null default now(),
  constraint promo_redemptions_user_code_unique unique (user_id, code)
);

create index if not exists promo_redemptions_user_idx
  on promo_redemptions (user_id, created_at desc);

-- Réglages globaux de l'application joueur, pilotés depuis Gestion
-- WinnerLife : maintenance, activation des jeux et annonce affichée à
-- l'accueil. Une seule ligne (`id = 'default'`) ; l'absence de ligne
-- correspond aux valeurs par défaut (aucune maintenance, tous les jeux
-- actifs, aucune annonce).
create table if not exists app_settings (
  id                     text primary key,
  maintenance_enabled    boolean not null default false,
  maintenance_message    text,
  announcement           text,
  community_enabled      boolean not null default true,
  recent_winners_enabled boolean not null default true,
  games                  jsonb not null default '{}'::jsonb,
  updated_at             timestamptz not null default now(),
  updated_by             text
);

alter table app_settings
  add column if not exists community_enabled boolean not null default true;
alter table app_settings
  add column if not exists recent_winners_enabled boolean not null default true;

-- Publicités (image et texte) diffusées dans l'application joueur et gérées
-- depuis Gestion WinnerLife. L'image est stockée encodée en base64 (comme
-- les pièces KYC) et servie uniquement par une route dédiée avec un type
-- contrôlé ; les listes ne renvoient jamais les octets.
create table if not exists advertisements (
  id          text primary key,
  title       text not null,
  body        text not null,
  active      boolean not null default true,
  sort_order  int not null default 0 check (sort_order >= 0),
  image_mime  text,
  image_data  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  updated_by  text
);

create index if not exists advertisements_active_idx
  on advertisements (active, sort_order, created_at desc);

-- Tournoi d'échecs par défaut, pour que l'app ait quelque chose à afficher.
insert into tournaments (id, name, game, format, entry_fee_gnf, max_players, rounds, move_time_ms, status)
values ('chess_tournoi_1', 'Échecs — Tournoi Pro', 'chess', 'swiss', 10000, 32, 5, 60000, 'open')
on conflict (id) do nothing;

-- Agrégateur de paiements interne au backend (Orange Money, MTN MoMo, sandbox).
-- Le backend reste l'unique autorité du portefeuille (table transactions) :
-- ces tables ne font que suivre les intentions de paiement, leurs événements,
-- les webhooks opérateurs reçus et l'historique des rapprochements.
create table if not exists payment_intents (
  id                       text primary key,
  reference                text not null unique,
  kind                     text not null check (kind in ('deposit', 'withdrawal')),
  transaction_id           text not null unique,
  user_id                  text not null,
  amount_gnf               bigint not null check (amount_gnf > 0),
  currency                 text not null default 'GNF',
  phone_number             text,
  operator                 text,
  provider                 text not null,
  provider_ref             text,
  provider_token           text,
  status                   text not null,
  failure_code             text,
  failure_message          text,
  instructions_json        text,
  payment_url              text,
  metadata_json            text,
  callback_status          text not null default 'none',
  callback_attempts        integer not null default 0,
  callback_next_attempt_at timestamptz,
  callback_last_error      text,
  callback_delivered_at    timestamptz,
  created_at               timestamptz not null,
  updated_at               timestamptz not null,
  expires_at               timestamptz,
  completed_at             timestamptz
);

create index if not exists payment_intents_status_idx
  on payment_intents (status, updated_at);
create index if not exists payment_intents_kind_idx
  on payment_intents (kind, created_at desc);
create index if not exists payment_intents_callback_idx
  on payment_intents (callback_status, callback_next_attempt_at);

create table if not exists payment_events (
  id          bigserial primary key,
  intent_id   text not null,
  event_type  text not null,
  message     text,
  data_json   text,
  created_at  timestamptz not null
);
create index if not exists payment_events_intent_idx
  on payment_events (intent_id, id desc);

create table if not exists webhook_events (
  id              bigserial primary key,
  provider        text not null,
  event_key       text not null,
  received_at     timestamptz not null,
  signature_valid integer not null default 0,
  payload_json    text,
  result          text,
  intent_id       text,
  constraint webhook_events_provider_event_key_key unique (provider, event_key)
);

create table if not exists reconciliation_runs (
  id             text primary key,
  started_at     timestamptz not null,
  finished_at    timestamptz,
  checked        integer not null default 0,
  updated        integer not null default 0,
  manual_review  integer not null default 0,
  errors         integer not null default 0,
  details_json   text
);

-- Lot 2 : Ligue virtuelle WinnerLife. Chaque journée dure trois minutes
-- (deux minutes de paris, une minute de matchs animés) et comporte quatre
-- matchs. Le scénario complet reste côté serveur jusqu'au coup d'envoi.
create table if not exists virtual_rounds (
  id            text primary key,
  round_number  int not null,
  status        text not null default 'open', -- open | finished
  created_at    timestamptz not null,
  starts_at     timestamptz not null,
  ends_at       timestamptz not null,
  settled_at    timestamptz
);

create index if not exists virtual_rounds_number_idx
  on virtual_rounds (round_number desc);

create table if not exists virtual_matches (
  id                text primary key,
  round_id          text not null references virtual_rounds(id) on delete cascade,
  position          int not null,
  home_team         text not null,
  away_team         text not null,
  home_odds_milli   int not null check (home_odds_milli >= 100),
  draw_odds_milli   int not null check (draw_odds_milli >= 100),
  away_odds_milli   int not null check (away_odds_milli >= 100),
  status            text not null default 'scheduled', -- scheduled | finished
  home_goals        int not null default 0,
  away_goals        int not null default 0,
  events            jsonb not null default '[]'::jsonb
);

create index if not exists virtual_matches_round_idx
  on virtual_matches (round_id, position);

create table if not exists virtual_bets (
  id                     text primary key,
  round_id               text not null references virtual_rounds(id) on delete cascade,
  match_id               text not null references virtual_matches(id) on delete cascade,
  user_id                text not null references users(id) on delete cascade,
  selection              text not null, -- home | draw | away
  odds_milli             int not null check (odds_milli >= 100),
  stake_gnf              bigint not null check (stake_gnf >= 100 and stake_gnf <= 500000),
  status                 text not null default 'pending', -- pending | won | lost
  payout_gnf             bigint not null default 0 check (payout_gnf >= 0),
  net_gnf                bigint not null default 0,
  balance_after_gnf      bigint not null check (balance_after_gnf >= 0),
  transaction_id         text references transactions(id),
  payout_transaction_id  text references transactions(id),
  idempotency_key        text not null,
  jackpot                jsonb,
  created_at             timestamptz not null default now(),
  settled_at             timestamptz,
  constraint virtual_bets_idempotency unique (user_id, idempotency_key)
);

create index if not exists virtual_bets_user_idx
  on virtual_bets (user_id, created_at desc);

create index if not exists virtual_bets_round_idx
  on virtual_bets (round_id, status);

-- Lot 2 : Loto / Tombola biquotidien. La graine est engagée par son
-- empreinte SHA-256 avant les ventes puis révélée après le tirage.
create table if not exists loto_draws (
  id              text primary key,
  scheduled_at    timestamptz not null unique,
  status          text not null default 'open', -- open | drawn
  seed            text not null,
  seed_hash       text not null,
  numbers         jsonb,
  carry_in_gnf    bigint not null default 0 check (carry_in_gnf >= 0),
  sales_gnf       bigint not null default 0 check (sales_gnf >= 0),
  prize_pool_gnf  bigint not null default 0 check (prize_pool_gnf >= 0),
  paid_gnf        bigint not null default 0 check (paid_gnf >= 0),
  carry_out_gnf   bigint not null default 0 check (carry_out_gnf >= 0),
  tiers           jsonb,
  drawn_at        timestamptz,
  created_at      timestamptz not null default now()
);

create index if not exists loto_draws_schedule_idx
  on loto_draws (scheduled_at);

create table if not exists loto_tickets (
  id                     text primary key,
  draw_id                text not null references loto_draws(id) on delete cascade,
  user_id                text not null references users(id) on delete cascade,
  numbers                jsonb not null,
  stake_gnf              bigint not null check (stake_gnf >= 100 and stake_gnf <= 500),
  status                 text not null default 'pending', -- pending | won | lost
  matches                int not null default 0,
  prize_gnf              bigint not null default 0 check (prize_gnf >= 0),
  transaction_id         text references transactions(id),
  payout_transaction_id  text references transactions(id),
  idempotency_key        text not null,
  created_at             timestamptz not null default now(),
  settled_at             timestamptz,
  constraint loto_tickets_idempotency unique (user_id, idempotency_key)
);

create index if not exists loto_tickets_user_idx
  on loto_tickets (user_id, created_at desc);

create index if not exists loto_tickets_draw_idx
  on loto_tickets (draw_id, status);

-- Lot 2 : Jackpot progressif communautaire. La cagnotte est alimentée par
-- 4 % de chaque mise éligible et repart de sa dotation après un gain.
create table if not exists jackpot_state (
  id          text primary key,
  pool_gnf    bigint not null default 10000 check (pool_gnf >= 0),
  seed_gnf    bigint not null default 10000 check (seed_gnf > 0),
  updated_at  timestamptz not null default now()
);

insert into jackpot_state (id, pool_gnf, seed_gnf)
values ('default', 10000, 10000)
on conflict (id) do nothing;

create table if not exists jackpot_wins (
  id              text primary key,
  user_id         text not null references users(id) on delete cascade,
  bet_key         text not null,
  game            text not null,
  stake_gnf       bigint not null,
  prize_gnf       bigint not null check (prize_gnf >= 0),
  transaction_id  text references transactions(id),
  created_at      timestamptz not null default now(),
  constraint jackpot_wins_key unique (user_id, bet_key)
);

create index if not exists jackpot_wins_created_idx
  on jackpot_wins (created_at desc);

-- Lot 3 : défis 1v1 P2P sur échecs. Le créateur (blancs) engage sa mise en
-- premier (`challenge_escrow`), l'adversaire (noirs) l'accepte en engageant la
-- sienne. Le vainqueur reçoit la cagnotte moins la commission serveur
-- (`challenge_payout`) ; une nulle ou une annulation rembourse les mises
-- (`challenge_refund`). Chaque mouvement d'argent est tracé dans `transactions`.
create table if not exists challenges (
  id              text primary key,
  creator_id      text not null references users(id) on delete cascade,
  opponent_id     text references users(id) on delete cascade,
  stake_gnf       bigint not null check (stake_gnf >= 100 and stake_gnf <= 500000),
  per_move_ms     int not null default 60000 check (per_move_ms >= 5000 and per_move_ms <= 600000),
  commission_bps  int not null default 500 check (commission_bps >= 0 and commission_bps <= 2000),
  status          text not null default 'open', -- open | playing | finished | cancelled | expired
  game_id         text,
  winner_id       text references users(id),
  result          text, -- creator_win | opponent_win | draw | cancelled | expired
  payout_gnf      bigint not null default 0 check (payout_gnf >= 0),
  commission_gnf  bigint not null default 0 check (commission_gnf >= 0),
  created_tx_id   text references transactions(id),
  accept_tx_id    text references transactions(id),
  payout_tx_id    text references transactions(id),
  created_at      timestamptz not null default now(),
  accepted_at     timestamptz,
  finished_at     timestamptz,
  expires_at      timestamptz not null
);

create unique index if not exists challenges_game_unique
  on challenges (game_id) where game_id is not null;

create index if not exists challenges_status_idx
  on challenges (status, expires_at);

create index if not exists challenges_creator_idx
  on challenges (creator_id, created_at desc);

create index if not exists challenges_opponent_idx
  on challenges (opponent_id, created_at desc);

-- Lot 3 : concours de pronostics football. La dotation initiale est fixée par
-- l'administrateur, puis chaque frais d'entrée vient l'alimenter. Le
-- classement n'est calculé qu'au règlement, quand tous les matchs du concours
-- sont réglés ou annulés.
create table if not exists pronostic_contests (
  id             text primary key,
  title          text not null,
  description    text not null default '',
  entry_fee_gnf  bigint not null default 0 check (entry_fee_gnf >= 0),
  prize_pool_gnf bigint not null default 0 check (prize_pool_gnf >= 0),
  status         text not null default 'open', -- open | closed | settled | cancelled
  closes_at      timestamptz not null,
  created_at     timestamptz not null default now(),
  closed_at      timestamptz,
  settled_at     timestamptz,
  cancelled_at   timestamptz
);

create index if not exists pronostic_contests_status_idx
  on pronostic_contests (status, closes_at);

create table if not exists pronostic_contest_matches (
  contest_id  text not null references pronostic_contests(id) on delete cascade,
  match_id    text not null references football_matches(id),
  position    int not null,
  primary key (contest_id, match_id)
);

create table if not exists pronostic_entries (
  id                     text primary key,
  contest_id             text not null references pronostic_contests(id) on delete cascade,
  user_id                text not null references users(id) on delete cascade,
  predictions            jsonb not null,
  points                 int not null default 0,
  correct_count          int not null default 0,
  rank_position          int,
  payout_gnf             bigint not null default 0 check (payout_gnf >= 0),
  transaction_id         text references transactions(id),
  payout_transaction_id  text references transactions(id),
  idempotency_key        text not null,
  created_at             timestamptz not null default now(),
  constraint pronostic_entries_contest_user unique (contest_id, user_id),
  constraint pronostic_entries_user_idempotency unique (user_id, idempotency_key)
);

create index if not exists pronostic_entries_contest_idx
  on pronostic_entries (contest_id, created_at asc);
