-- Settling predictions: did the outcome happen, and how far off was the probability?

CREATE FUNCTION did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer)
RETURNS boolean
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    -- Without goals the comparisons give NULL: not known yet
    CASE p_market_code || ' ' || p_outcome_code
        WHEN '1X2 H'  THEN RETURN p_home_goals > p_away_goals;
        WHEN '1X2 D'  THEN RETURN p_home_goals = p_away_goals;
        WHEN '1X2 A'  THEN RETURN p_home_goals < p_away_goals;
        WHEN 'OU25 O' THEN RETURN p_home_goals + p_away_goals > 2.5;
        WHEN 'OU25 U' THEN RETURN p_home_goals + p_away_goals < 2.5;
        -- A new market needs its own rule here. Without this error its predictions would never be settled
        ELSE RAISE EXCEPTION 'no rule for outcome % of market %', p_outcome_code, p_market_code;
    END CASE;
END;
$$;

COMMENT ON FUNCTION did_outcome_occur(text, text, integer, integer) IS 'Did this outcome happen with this final score? NULL when the match is not played yet';
