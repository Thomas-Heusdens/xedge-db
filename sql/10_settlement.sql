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

-- Runs for every prediction, just before the row is written. Values that the user fills in for
-- outcome_occurred and brier_score are replaced, so they always follow from the score.
CREATE FUNCTION settle_prediction() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    -- A match or outcome that does not exist gives no row and so NULL. The foreign key then refuses it
    SELECT did_outcome_occur(mk.code, o.outcome_code, m.home_goals, m.away_goals)
    INTO NEW.outcome_occurred
    FROM matches m
    CROSS JOIN outcomes o
    JOIN markets mk ON mk.market_id = o.market_id
    WHERE m.match_id = NEW.match_id
      AND o.market_id = NEW.market_id AND o.outcome_code = NEW.outcome_code;

    -- As a number, true is 1 and false is 0. NULL stays NULL
    NEW.brier_score := (NEW.probability - NEW.outcome_occurred::integer) ^ 2;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION settle_prediction() IS 'Trigger function: fills in outcome_occurred and brier_score of a prediction from the score of its match';

CREATE TRIGGER trg_predictions_settle
BEFORE INSERT OR UPDATE ON predictions
FOR EACH ROW EXECUTE FUNCTION settle_prediction();

COMMENT ON TRIGGER trg_predictions_settle ON predictions IS 'Settles every prediction when it is written, also when the match was already played';

-- Runs for every match whose final score changed. It calculates nothing itself: the update makes
-- trg_predictions_settle run, so the rule exists only once.
CREATE FUNCTION settle_match_predictions() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE predictions SET probability = probability WHERE match_id = NEW.match_id;
    RETURN NULL;     -- an AFTER trigger cannot change the row any more, so this value is ignored
END;
$$;

COMMENT ON FUNCTION settle_match_predictions() IS 'Trigger function: settles all predictions of a match again';

-- AFTER, because settle_prediction reads the score from matches, where it must already be the new one
CREATE TRIGGER trg_matches_settle_predictions
AFTER UPDATE OF home_goals, away_goals ON matches
FOR EACH ROW
WHEN (OLD.home_goals IS DISTINCT FROM NEW.home_goals OR OLD.away_goals IS DISTINCT FROM NEW.away_goals)
EXECUTE FUNCTION settle_match_predictions();

COMMENT ON TRIGGER trg_matches_settle_predictions ON matches IS 'Settles the predictions of a match when it gets a final score, and again when the score is corrected';
