-- xEdge schema: all tables with their keys, constraints and comments.
-- Parent tables come before child tables, because a foreign key can only point to
-- a table that already exists. The design choices are explained in docs/ontwerp.md.
--
-- NULL and CHECK: a CHECK only rejects a row when its condition is FALSE. With a NULL
-- value the condition is unknown and the row is accepted. Columns that may be empty
-- therefore need no extra "OR column IS NULL".

-- ---------------------------------------------------------------------------
-- Competitions, seasons, stadiums and teams
-- ---------------------------------------------------------------------------

CREATE TABLE competitions (
    competition_id smallint GENERATED ALWAYS AS IDENTITY,
    code           text NOT NULL,
    name           text NOT NULL,
    country        text NOT NULL,
    CONSTRAINT pk_competitions_competition_id PRIMARY KEY (competition_id),
    CONSTRAINT uq_competitions_code UNIQUE (code)
);

COMMENT ON TABLE competitions IS 'Football leagues, one row per league';
COMMENT ON COLUMN competitions.code IS 'League code used by football-data.co.uk, e.g. E0 or B1';

CREATE TABLE seasons (
    season_id  smallint GENERATED ALWAYS AS IDENTITY,
    start_year smallint NOT NULL,
    CONSTRAINT pk_seasons_season_id PRIMARY KEY (season_id),
    CONSTRAINT uq_seasons_start_year UNIQUE (start_year),
    CONSTRAINT chk_seasons_start_year CHECK (start_year BETWEEN 1990 AND 2100)
);

COMMENT ON TABLE seasons IS 'Football seasons, one row per season';
COMMENT ON COLUMN seasons.start_year IS 'Year in which the season starts: 2019 means 2019/20';

CREATE TABLE stadiums (
    stadium_id  integer GENERATED ALWAYS AS IDENTITY,
    wikidata_id text NOT NULL,
    name        text NOT NULL,
    latitude    numeric(8,6),
    longitude   numeric(9,6),
    capacity    integer,
    CONSTRAINT pk_stadiums_stadium_id PRIMARY KEY (stadium_id),
    CONSTRAINT uq_stadiums_wikidata_id UNIQUE (wikidata_id),
    CONSTRAINT chk_stadiums_wikidata_id CHECK (wikidata_id ~ '^Q[1-9][0-9]*$'),
    CONSTRAINT chk_stadiums_latitude CHECK (latitude BETWEEN -90 AND 90),
    CONSTRAINT chk_stadiums_longitude CHECK (longitude BETWEEN -180 AND 180),
    CONSTRAINT chk_stadiums_coordinates CHECK ((latitude IS NULL) = (longitude IS NULL)),
    CONSTRAINT chk_stadiums_capacity CHECK (capacity > 0)
);

COMMENT ON TABLE stadiums IS 'Stadiums from Wikidata. Separate from teams because two teams can share one stadium';
COMMENT ON COLUMN stadiums.wikidata_id IS 'Wikidata Q-ID of the stadium, e.g. Q123';
COMMENT ON COLUMN stadiums.latitude IS 'Degrees north. Filled together with longitude, or both empty';
COMMENT ON COLUMN stadiums.longitude IS 'Degrees east. Filled together with latitude, or both empty';

CREATE TABLE teams (
    team_id    integer GENERATED ALWAYS AS IDENTITY,
    name       text NOT NULL,
    stadium_id integer,
    CONSTRAINT pk_teams_team_id PRIMARY KEY (team_id),
    CONSTRAINT uq_teams_name UNIQUE (name),
    CONSTRAINT fk_teams_stadium_id FOREIGN KEY (stadium_id) REFERENCES stadiums (stadium_id)
);

COMMENT ON TABLE teams IS 'Football clubs. Spellings used by other sources are in team_aliases';
COMMENT ON COLUMN teams.stadium_id IS 'Home stadium. Empty when Wikidata has no usable stadium for the club';

-- ---------------------------------------------------------------------------
-- Matches and statistics
-- ---------------------------------------------------------------------------

CREATE TABLE matches (
    match_id       integer GENERATED ALWAYS AS IDENTITY,
    competition_id smallint NOT NULL,
    season_id      smallint NOT NULL,
    home_team_id   integer NOT NULL,
    away_team_id   integer NOT NULL,
    match_date     date NOT NULL,
    kickoff_time   time,
    home_goals     smallint,
    away_goals     smallint,
    ht_home_goals  smallint,
    ht_away_goals  smallint,
    CONSTRAINT pk_matches_match_id PRIMARY KEY (match_id),
    CONSTRAINT uq_matches_home_away_date UNIQUE (home_team_id, away_team_id, match_date),
    CONSTRAINT fk_matches_competition_id FOREIGN KEY (competition_id) REFERENCES competitions (competition_id),
    CONSTRAINT fk_matches_season_id FOREIGN KEY (season_id) REFERENCES seasons (season_id),
    CONSTRAINT fk_matches_home_team_id FOREIGN KEY (home_team_id) REFERENCES teams (team_id),
    CONSTRAINT fk_matches_away_team_id FOREIGN KEY (away_team_id) REFERENCES teams (team_id),
    CONSTRAINT chk_matches_teams_differ CHECK (home_team_id <> away_team_id),
    CONSTRAINT chk_matches_home_goals CHECK (home_goals >= 0),
    CONSTRAINT chk_matches_away_goals CHECK (away_goals >= 0),
    CONSTRAINT chk_matches_goals_complete CHECK ((home_goals IS NULL) = (away_goals IS NULL)),
    CONSTRAINT chk_matches_ht_home_goals CHECK (ht_home_goals BETWEEN 0 AND home_goals),
    CONSTRAINT chk_matches_ht_away_goals CHECK (ht_away_goals BETWEEN 0 AND away_goals),
    CONSTRAINT chk_matches_ht_goals_complete CHECK ((ht_home_goals IS NULL) = (ht_away_goals IS NULL))
);

COMMENT ON TABLE matches IS 'One row per match. The result (home win, draw, away win) follows from the goals and is not stored';
COMMENT ON COLUMN matches.match_date IS 'Part of the unique key: in the Belgian play-offs the same fixture can occur twice in a season';
COMMENT ON COLUMN matches.kickoff_time IS 'Kick-off in UK time, for every league, as delivered by the source';
COMMENT ON COLUMN matches.home_goals IS 'Full-time goals. Empty until the match is played';
COMMENT ON COLUMN matches.away_goals IS 'Full-time goals. Empty until the match is played';
COMMENT ON COLUMN matches.ht_home_goals IS 'Half-time goals. Empty when the source does not give them';
COMMENT ON COLUMN matches.ht_away_goals IS 'Half-time goals. Empty when the source does not give them';

CREATE TABLE match_team_stats (
    match_id        integer NOT NULL,
    is_home         boolean NOT NULL,
    shots           smallint,
    shots_on_target smallint,
    corners         smallint,
    fouls           smallint,
    yellow_cards    smallint,
    red_cards       smallint,
    expected_goals  numeric(4,2),
    CONSTRAINT pk_match_team_stats_match_is_home PRIMARY KEY (match_id, is_home),
    CONSTRAINT fk_match_team_stats_match_id FOREIGN KEY (match_id) REFERENCES matches (match_id),
    CONSTRAINT chk_match_team_stats_shots CHECK (shots >= 0),
    CONSTRAINT chk_match_team_stats_shots_on_target CHECK (shots_on_target >= 0),
    CONSTRAINT chk_match_team_stats_corners CHECK (corners >= 0),
    CONSTRAINT chk_match_team_stats_fouls CHECK (fouls >= 0),
    CONSTRAINT chk_match_team_stats_yellow_cards CHECK (yellow_cards >= 0),
    CONSTRAINT chk_match_team_stats_red_cards CHECK (red_cards >= 0),
    CONSTRAINT chk_match_team_stats_expected_goals CHECK (expected_goals >= 0)
);

COMMENT ON TABLE match_team_stats IS 'Statistics, one row per team per match. Empty values were not delivered by the source';
COMMENT ON COLUMN match_team_stats.is_home IS 'True for the home team, false for the away team. The team itself follows from matches';
COMMENT ON COLUMN match_team_stats.shots_on_target IS 'Stored as delivered: in one source row it is higher than shots';
COMMENT ON COLUMN match_team_stats.expected_goals IS 'xG. Empty where no source provides it';

-- ---------------------------------------------------------------------------
-- Odds
-- ---------------------------------------------------------------------------

CREATE TABLE odds_sources (
    odds_source_id smallint GENERATED ALWAYS AS IDENTITY,
    code           text NOT NULL,
    name           text NOT NULL,
    CONSTRAINT pk_odds_sources_odds_source_id PRIMARY KEY (odds_source_id),
    CONSTRAINT uq_odds_sources_code UNIQUE (code)
);

COMMENT ON TABLE odds_sources IS 'Where an odd comes from: a bookmaker, a betting exchange, or the market average or maximum';
COMMENT ON COLUMN odds_sources.code IS 'Column prefix used by football-data.co.uk, e.g. B365 or Avg';

CREATE TABLE markets (
    market_id smallint GENERATED ALWAYS AS IDENTITY,
    code      text NOT NULL,
    name      text NOT NULL,
    CONSTRAINT pk_markets_market_id PRIMARY KEY (market_id),
    CONSTRAINT uq_markets_code UNIQUE (code)
);

COMMENT ON TABLE markets IS 'Types of bets, e.g. 1X2 or over/under 2.5 goals';

CREATE TABLE outcomes (
    market_id    smallint NOT NULL,
    outcome_code text NOT NULL,
    name         text NOT NULL,
    CONSTRAINT pk_outcomes_market_outcome PRIMARY KEY (market_id, outcome_code),
    CONSTRAINT fk_outcomes_market_id FOREIGN KEY (market_id) REFERENCES markets (market_id)
);

COMMENT ON TABLE outcomes IS 'Possible outcomes per market. A code only has a meaning together with its market';
COMMENT ON COLUMN outcomes.outcome_code IS 'Short code within the market, e.g. H, D and A for 1X2';

CREATE TABLE odds (
    match_id       integer NOT NULL,
    market_id      smallint NOT NULL,
    outcome_code   text NOT NULL,
    odds_source_id smallint NOT NULL,
    is_closing     boolean NOT NULL,
    odd            numeric(6,2) NOT NULL,
    CONSTRAINT pk_odds_match_market_outcome_source_closing
        PRIMARY KEY (match_id, market_id, outcome_code, odds_source_id, is_closing),
    CONSTRAINT fk_odds_match_id FOREIGN KEY (match_id) REFERENCES matches (match_id),
    CONSTRAINT fk_odds_outcome FOREIGN KEY (market_id, outcome_code) REFERENCES outcomes (market_id, outcome_code),
    CONSTRAINT fk_odds_odds_source_id FOREIGN KEY (odds_source_id) REFERENCES odds_sources (odds_source_id),
    CONSTRAINT chk_odds_odd CHECK (odd > 1)
);

COMMENT ON TABLE odds IS 'One row per odd. The primary key blocks duplicate odds';
COMMENT ON COLUMN odds.is_closing IS 'True for the last odd before kick-off, false for the earlier pre-match odd';
COMMENT ON COLUMN odds.odd IS 'Decimal odd: payout per 1 unit staked, so always higher than 1';

-- ---------------------------------------------------------------------------
-- Data sources, team aliases and ratings
-- ---------------------------------------------------------------------------

CREATE TABLE data_sources (
    data_source_id smallint GENERATED ALWAYS AS IDENTITY,
    code           text NOT NULL,
    name           text NOT NULL,
    CONSTRAINT pk_data_sources_data_source_id PRIMARY KEY (data_source_id),
    CONSTRAINT uq_data_sources_code UNIQUE (code)
);

COMMENT ON TABLE data_sources IS 'Where team names and ratings come from. Separate from odds_sources, so an odd can never point to a source without odds';

CREATE TABLE team_aliases (
    data_source_id smallint NOT NULL,
    alias          text NOT NULL,
    team_id        integer NOT NULL,
    CONSTRAINT pk_team_aliases_source_alias PRIMARY KEY (data_source_id, alias),
    CONSTRAINT fk_team_aliases_data_source_id FOREIGN KEY (data_source_id) REFERENCES data_sources (data_source_id),
    CONSTRAINT fk_team_aliases_team_id FOREIGN KEY (team_id) REFERENCES teams (team_id)
);

COMMENT ON TABLE team_aliases IS 'How each source names a team. Within one source an alias points to exactly one team';
COMMENT ON COLUMN team_aliases.alias IS 'Team name or identifier in that source. For Wikidata this is the Q-ID of the club';

CREATE TABLE team_ratings (
    team_id        integer NOT NULL,
    data_source_id smallint NOT NULL,
    valid_from     date NOT NULL,
    rating         numeric(6,2) NOT NULL,
    CONSTRAINT pk_team_ratings_team_source_from PRIMARY KEY (team_id, data_source_id, valid_from),
    CONSTRAINT fk_team_ratings_team_id FOREIGN KEY (team_id) REFERENCES teams (team_id),
    CONSTRAINT fk_team_ratings_data_source_id FOREIGN KEY (data_source_id) REFERENCES data_sources (data_source_id),
    CONSTRAINT chk_team_ratings_rating CHECK (rating > 0)
);

COMMENT ON TABLE team_ratings IS 'Strength of a team over time (Elo). A rating ends when the next one starts, so ratings cannot overlap';
COMMENT ON COLUMN team_ratings.valid_from IS 'First day on which this rating counts';

-- ---------------------------------------------------------------------------
-- Model versions and predictions
-- ---------------------------------------------------------------------------

CREATE TABLE model_versions (
    model_version_id smallint GENERATED ALWAYS AS IDENTITY,
    name             text NOT NULL,
    description      text NOT NULL,
    created_at       timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_model_versions_model_version_id PRIMARY KEY (model_version_id),
    CONSTRAINT uq_model_versions_name UNIQUE (name)
);

COMMENT ON TABLE model_versions IS 'Versions of the prediction model, so old predictions stay comparable with new ones';

CREATE TABLE predictions (
    match_id         integer NOT NULL,
    market_id        smallint NOT NULL,
    outcome_code     text NOT NULL,
    model_version_id smallint NOT NULL,
    probability      numeric(6,5) NOT NULL,
    outcome_occurred boolean,
    brier_score      numeric(11,10),
    CONSTRAINT pk_predictions_match_market_outcome_version
        PRIMARY KEY (match_id, market_id, outcome_code, model_version_id),
    CONSTRAINT fk_predictions_match_id FOREIGN KEY (match_id) REFERENCES matches (match_id),
    CONSTRAINT fk_predictions_outcome FOREIGN KEY (market_id, outcome_code) REFERENCES outcomes (market_id, outcome_code),
    CONSTRAINT fk_predictions_model_version_id FOREIGN KEY (model_version_id) REFERENCES model_versions (model_version_id),
    CONSTRAINT chk_predictions_probability CHECK (probability BETWEEN 0 AND 1),
    CONSTRAINT chk_predictions_brier_score CHECK (brier_score BETWEEN 0 AND 1),
    CONSTRAINT chk_predictions_settled CHECK ((outcome_occurred IS NULL) = (brier_score IS NULL))
);

COMMENT ON TABLE predictions IS 'Calculated probability per match, outcome and model version';
COMMENT ON COLUMN predictions.outcome_occurred IS 'Did this outcome happen? Empty until the match is played. Can be derived from the goals, stored on purpose for fast track records';
COMMENT ON COLUMN predictions.brier_score IS 'Squared error: (probability - 1)^2 if the outcome happened, probability^2 if not. Lower is better. Stored on purpose, like outcome_occurred';

-- ---------------------------------------------------------------------------
-- Users, followed matches and bets (designed now, empty until the web app exists)
-- ---------------------------------------------------------------------------

CREATE TABLE app_users (
    user_id      integer GENERATED ALWAYS AS IDENTITY,
    email        text NOT NULL,
    display_name text NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_app_users_user_id PRIMARY KEY (user_id),
    CONSTRAINT uq_app_users_email UNIQUE (email),
    CONSTRAINT chk_app_users_email CHECK (email = lower(email) AND email LIKE '%_@_%')
);

COMMENT ON TABLE app_users IS 'Accounts of the web app. Holds no passwords';
COMMENT ON COLUMN app_users.email IS 'Always in lower case, so one address cannot register twice with different capitals';

CREATE TABLE followed_matches (
    user_id     integer NOT NULL,
    match_id    integer NOT NULL,
    followed_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_followed_matches_user_match PRIMARY KEY (user_id, match_id),
    CONSTRAINT fk_followed_matches_user_id FOREIGN KEY (user_id) REFERENCES app_users (user_id) ON DELETE CASCADE,
    CONSTRAINT fk_followed_matches_match_id FOREIGN KEY (match_id) REFERENCES matches (match_id)
);

COMMENT ON TABLE followed_matches IS 'Which user follows which match. Deleted together with the user';

CREATE TABLE bets (
    bet_id       integer GENERATED ALWAYS AS IDENTITY,
    user_id      integer NOT NULL,
    match_id     integer NOT NULL,
    market_id    smallint NOT NULL,
    outcome_code text NOT NULL,
    stake        numeric(10,2) NOT NULL,
    odd          numeric(6,2) NOT NULL,
    placed_at    timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_bets_bet_id PRIMARY KEY (bet_id),
    CONSTRAINT fk_bets_user_id FOREIGN KEY (user_id) REFERENCES app_users (user_id) ON DELETE CASCADE,
    CONSTRAINT fk_bets_match_id FOREIGN KEY (match_id) REFERENCES matches (match_id),
    CONSTRAINT fk_bets_outcome FOREIGN KEY (market_id, outcome_code) REFERENCES outcomes (market_id, outcome_code),
    CONSTRAINT chk_bets_stake CHECK (stake > 0),
    CONSTRAINT chk_bets_odd CHECK (odd > 1)
);

COMMENT ON TABLE bets IS 'Bets a user tracks in the app. Deleted together with the user';
COMMENT ON COLUMN bets.odd IS 'The odd the user really got, which can differ from every odd in the odds table';
