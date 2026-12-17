-- From odds to probabilities.

CREATE FUNCTION implied_probability(p_odd numeric) RETURNS numeric
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    -- The table odds already refuses such a value, so here it is a mistake of the caller
    IF p_odd <= 1 THEN
        RAISE EXCEPTION 'an odd must be higher than 1, not %', p_odd;
    END IF;
    RETURN 1 / p_odd;
END;
$$;

COMMENT ON FUNCTION implied_probability(numeric) IS 'Probability according to the source of the odd: 1 divided by the odd. The margin of the source is still included';

-- Divides the implied probability of one odd by the total of its market, so the outcomes of a market
-- add up to 1. All odds must come from the same match, market, source and moment.
CREATE FUNCTION remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer) RETURNS numeric
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    v_market_odd numeric;
    v_total      numeric := 0;
BEGIN
    -- With a missing odd the total is too low, and every probability would be too high
    IF cardinality(p_market_odds) IS DISTINCT FROM p_outcome_count THEN
        RETURN NULL;
    END IF;

    -- An odd that is NULL makes the total NULL, and then the result is NULL too
    FOREACH v_market_odd IN ARRAY p_market_odds LOOP
        v_total := v_total + implied_probability(v_market_odd);
    END LOOP;

    RETURN implied_probability(p_odd) / v_total;
END;
$$;

COMMENT ON FUNCTION remove_margin(numeric, numeric[], integer) IS 'Probability of one outcome without the margin of the source. Gives NULL when the market does not have an odd for every outcome';
