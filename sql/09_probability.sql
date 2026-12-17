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
