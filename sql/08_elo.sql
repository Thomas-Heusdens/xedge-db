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
