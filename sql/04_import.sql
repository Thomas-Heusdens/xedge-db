-- Import: moves the football-data.co.uk lines from staging to the real tables.

CREATE FUNCTION parse_odd(p_value text) RETURNS numeric
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    v_odd odds.odd%TYPE;
BEGIN
    -- Only digits, with or without decimals. This stops values like '#'
    IF p_value ~ '^[0-9]+(\.[0-9]+)?$' THEN
        v_odd := p_value;
        -- The same rule as chk_odds_odd on the table odds
        IF v_odd > 1 THEN
            RETURN v_odd;
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION parse_odd(text) IS 'Turns the text of an odd into a number. Gives NULL when the text is not a valid odd, so the import can skip it';
