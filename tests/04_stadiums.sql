-- Tests for sql/07_import_stadiums.sql. Uses its own made-up clubs, so it works with and without
-- real data. The real staging rows are removed first; the ROLLBACK at the end brings them back.

BEGIN;

DELETE FROM staging.wikidata_stadiums;
DELETE FROM staging.wikidata_clubs;

-- must_stop() calls the procedure and expects an error with the given text
CREATE PROCEDURE pg_temp.must_stop(p_expected_error text)
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        CALL import_stadiums();
    EXCEPTION WHEN OTHERS THEN
        IF position(p_expected_error IN SQLERRM) = 0 THEN
            RAISE EXCEPTION 'expected an error with "%" but got "%"', p_expected_error, SQLERRM;
        END IF;
        RETURN;
    END;
    RAISE EXCEPTION 'import_stadiums() did not stop';
END;
$$;

CALL pg_temp.must_stop('no lines in staging.wikidata_stadiums');

INSERT INTO teams (name)
VALUES ('Test Moved'), ('Test Two'), ('Test Shared'), ('Test Returned'), ('Test No Point'),
       ('Test Bad Point'), ('Test Only Old'), ('Test Not In File'), ('Test Not In List');

INSERT INTO staging.wikidata_clubs (team_name, wikidata_id)
VALUES ('Test Moved', 'Q990000001'), ('Test Two', 'Q990000002'), ('Test Shared', 'Q990000003'),
       ('Test Returned', 'Q990000004'), ('Test No Point', 'Q990000005'), ('Test Bad Point', 'Q990000006'),
       ('Test Only Old', 'Q990000007'), ('Test Not In File', 'Q990000008');

-- Club and stadium are written as numbers here and get their web address below
INSERT INTO staging.wikidata_stadiums (file_name, line_number, club, "venueLabel", venue, coord, capacity, until)
VALUES -- The largest stadium is the one the club has left
       ('test.csv',  2, '1',  'Old Ground',    '101', 'Point(1.5 50.5)',   '90000', '2006-05-07T00:00:00Z'),
       ('test.csv',  3, '1',  'New Ground',    '102', 'Point(-2.25 51.5)', '30000', NULL),
       -- Two stadiums in use. As text '9000' is higher than '34700', as a number it is not
       ('test.csv',  4, '2',  'Small Ground',  '103', 'Point(3 52)',       '9000',  NULL),
       ('test.csv',  5, '2',  'Large Ground',  '104', 'Point(4 53)',       '34700', NULL),
       ('test.csv',  6, '3',  'New Ground',    '102', 'Point(-2.25 51.5)', '30000', NULL),
       -- Left and came back. The stadium has two capacities and two coordinates
       ('test.csv',  7, '4',  'Back Ground',   '105', 'Point(5 54)',       '21000', '2023-08-07T00:00:00Z'),
       ('test.csv',  8, '4',  'Back Ground',   '105', 'Point(5.0001 54)',  '41000', NULL),
       ('test.csv',  9, '5',  'No Point',      '106', NULL,                '5000',  NULL),
       ('test.csv', 10, '6',  'Bad Point',     '107', 'somewhere',         '5000',  NULL),
       ('test.csv', 11, '7',  'Left Ground',   '108', 'Point(6 55)',       '5000',  '2002-01-01T00:00:00Z'),
       -- A club that is not in our list
       ('test.csv', 12, '99', 'Other Ground',  '109', 'Point(7 56)',       '5000',  NULL);

UPDATE staging.wikidata_stadiums
SET club  = 'http://www.wikidata.org/entity/Q99' || lpad(club, 7, '0'),
    venue = 'http://www.wikidata.org/entity/Q99' || lpad(venue, 7, '0');

-- The normal case, called twice: the second call must not add or change anything
CALL import_stadiums();
CREATE TEMP TABLE first_stadiums ON COMMIT DROP AS SELECT * FROM stadiums;
CREATE TEMP TABLE first_teams ON COMMIT DROP AS SELECT * FROM teams;
CREATE TEMP TABLE first_aliases ON COMMIT DROP AS SELECT * FROM team_aliases;
CALL import_stadiums();

DO $$
DECLARE
    v_found text;
BEGIN
    SELECT string_agg(concat_ws(' ', t.name || ':', s.name, trim_scale(s.latitude), trim_scale(s.longitude),
                                coalesce(s.capacity::text, 'no capacity')), '; ' ORDER BY t.name COLLATE "C") INTO v_found
    FROM teams t
    JOIN stadiums s ON s.stadium_id = t.stadium_id
    WHERE t.name LIKE 'Test %';
    IF v_found IS DISTINCT FROM 'Test Moved: New Ground 51.5 -2.25 30000; '
                             || 'Test Returned: Back Ground 54 5 no capacity; '
                             || 'Test Shared: New Ground 51.5 -2.25 30000; '
                             || 'Test Two: Large Ground 53 4 34700' THEN
        RAISE EXCEPTION 'wrong stadiums: %', v_found;
    END IF;

    -- Only the chosen stadiums, and the shared one only once
    SELECT string_agg(name, ', ' ORDER BY name COLLATE "C") INTO v_found
    FROM stadiums WHERE wikidata_id LIKE 'Q990000%';
    IF v_found IS DISTINCT FROM 'Back Ground, Large Ground, New Ground' THEN
        RAISE EXCEPTION 'wrong rows in stadiums: %', v_found;
    END IF;

    -- Every club in the list gets its Q-ID, also without a stadium
    SELECT string_agg(a.alias, ' ' ORDER BY a.alias) INTO v_found
    FROM team_aliases a
    JOIN data_sources d ON d.data_source_id = a.data_source_id
    JOIN teams t ON t.team_id = a.team_id
    JOIN staging.wikidata_clubs c ON c.team_name = t.name AND c.wikidata_id = a.alias
    WHERE d.code = 'wikidata' AND t.name LIKE 'Test %';
    IF v_found IS DISTINCT FROM 'Q990000001 Q990000002 Q990000003 Q990000004 Q990000005 Q990000006 Q990000007 Q990000008' THEN
        RAISE EXCEPTION 'wrong aliases: %', v_found;
    END IF;

    IF EXISTS (SELECT * FROM stadiums EXCEPT SELECT * FROM first_stadiums)
       OR (SELECT count(*) FROM stadiums) <> (SELECT count(*) FROM first_stadiums)
       OR EXISTS (SELECT * FROM teams EXCEPT SELECT * FROM first_teams)
       OR EXISTS (SELECT * FROM team_aliases EXCEPT SELECT * FROM first_aliases)
       OR (SELECT count(*) FROM team_aliases) <> (SELECT count(*) FROM first_aliases) THEN
        RAISE EXCEPTION 'the second call changed something';
    END IF;
END;
$$;

-- A club that is not in teams stops the import
INSERT INTO staging.wikidata_clubs (team_name, wikidata_id) VALUES ('Test Unknown', 'Q990000010');
CALL pg_temp.must_stop('1 club(s) in staging.wikidata_clubs are not in table teams');

ROLLBACK;
