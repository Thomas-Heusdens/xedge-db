-- Our own Elo rating: the strength of every team over time, calculated from matches.

CREATE FUNCTION elo_expected_score(p_home_rating numeric, p_away_rating numeric) RETURNS numeric
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    -- Home teams score 0.557 on average in our matches. That equals 40 points
    c_home_advantage CONSTANT numeric := 40;
BEGIN
    -- With a lead of 400 points, a team scores 10 times as much as its opponent
    RETURN 1 / (1 + 10 ^ ((p_away_rating - p_home_rating - c_home_advantage) / 400));
END;
$$;

COMMENT ON FUNCTION elo_expected_score(numeric, numeric) IS 'Score that the home team gets on average: win = 1, draw = 0.5, loss = 0. The away team gets the rest. Includes the home advantage';

-- Calculates all Elo ratings again from zero. Deleting the old ones first is needed, because one
-- match changes every rating after it. It does not COMMIT: the caller decides.
CREATE PROCEDURE calculate_elo()
LANGUAGE plpgsql AS $$
DECLARE
    c_k            CONSTANT numeric := 20;      -- how fast a rating changes
    c_start_first  CONSTANT numeric := 1500;    -- start rating in the first season
    c_start_later  CONSTANT numeric := 1400;    -- start rating of a team that joins later
    v_data_source_id data_sources.data_source_id%TYPE;
    v_first_year     seasons.start_year%TYPE;
    v_match          record;
    v_home_rating    team_ratings.rating%TYPE;
    v_away_rating    team_ratings.rating%TYPE;
    v_change         team_ratings.rating%TYPE;
BEGIN
    SELECT data_source_id INTO STRICT v_data_source_id FROM data_sources WHERE code = 'elo';

    DELETE FROM team_ratings WHERE data_source_id = v_data_source_id;

    -- 1. Start ratings. A team gets one in every season in which it plays but did not play the
    --    season before: in the first season, after a promotion, and when it comes back

    SELECT min(s.start_year) INTO v_first_year
    FROM matches m
    JOIN seasons s ON s.season_id = m.season_id;

    WITH team_seasons AS (
        SELECT t.team_id, s.start_year, min(m.match_date) AS first_match
        FROM matches m
        JOIN seasons s ON s.season_id = m.season_id
        CROSS JOIN LATERAL (VALUES (m.home_team_id), (m.away_team_id)) AS t (team_id)
        GROUP BY t.team_id, s.start_year
    )
    INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating)
    SELECT ts.team_id, v_data_source_id, ts.first_match,
           CASE WHEN ts.start_year = v_first_year THEN c_start_first ELSE c_start_later END
    FROM team_seasons ts
    WHERE NOT EXISTS (SELECT 1 FROM team_seasons previous
                      WHERE previous.team_id = ts.team_id
                        AND previous.start_year = ts.start_year - 1);

    -- 2. All played matches, from old to new, because every match needs the ratings before it

    FOR v_match IN
        SELECT match_date, home_team_id, away_team_id,
               CASE WHEN home_goals > away_goals THEN 1
                    WHEN home_goals = away_goals THEN 0.5
                    ELSE 0 END AS home_score
        FROM matches
        WHERE home_goals IS NOT NULL
        ORDER BY match_date, match_id
    LOOP
        -- The rating that counts on the day of the match is the last one that has started
        SELECT rating INTO STRICT v_home_rating
        FROM team_ratings
        WHERE team_id = v_match.home_team_id AND data_source_id = v_data_source_id
          AND valid_from <= v_match.match_date
        ORDER BY valid_from DESC
        LIMIT 1;

        SELECT rating INTO STRICT v_away_rating
        FROM team_ratings
        WHERE team_id = v_match.away_team_id AND data_source_id = v_data_source_id
          AND valid_from <= v_match.match_date
        ORDER BY valid_from DESC
        LIMIT 1;

        -- v_change has the type of the column rating, so it is rounded to 2 decimals here
        v_change := c_k * (v_match.home_score - elo_expected_score(v_home_rating, v_away_rating));

        -- What one team wins, the other one loses. The new ratings count from the day after, so
        -- a match never uses its own result
        INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating)
        VALUES (v_match.home_team_id, v_data_source_id, v_match.match_date + 1, v_home_rating + v_change),
               (v_match.away_team_id, v_data_source_id, v_match.match_date + 1, v_away_rating - v_change);
    END LOOP;
END;
$$;

COMMENT ON PROCEDURE calculate_elo() IS 'Calculates the Elo ratings of all teams again from all played matches and stores them in team_ratings. Call it after loading matches';
