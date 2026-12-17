-- Staging: the CSV files with stadiums from Wikidata, stored exactly as delivered.
-- The same idea as staging.football_data: every value is text, checking happens afterwards.

-- The column names are the names from the CSV. "from" needs double quotes because it is an SQL
-- word, "clubLabel" and "venueLabel" because of the capital.
CREATE TABLE staging.wikidata_stadiums (
    -- Where the line comes from. Added while loading, not in the CSV
    file_name    text,
    line_number  integer,

    club         text,
    "clubLabel"  text,
    venue        text,
    "venueLabel" text,
    coord        text,
    capacity     text,
    "from"       text,
    until        text,

    CONSTRAINT pk_wikidata_stadiums_file_line PRIMARY KEY (file_name, line_number)
);

COMMENT ON TABLE staging.wikidata_stadiums IS 'One row per line of a Wikidata CSV file, all values as text. A club has several lines when it had several stadiums, or when Wikidata gives several values for one stadium';
COMMENT ON COLUMN staging.wikidata_stadiums.file_name IS 'Name of the file, e.g. stadiums_E0.csv';
COMMENT ON COLUMN staging.wikidata_stadiums.line_number IS 'Line in the CSV file. The header is line 1, so the first stadium is line 2';
COMMENT ON COLUMN staging.wikidata_stadiums.club IS 'Web address of the club in Wikidata. It ends with the Q-ID';
COMMENT ON COLUMN staging.wikidata_stadiums.venue IS 'Web address of the stadium in Wikidata. It ends with the Q-ID';
COMMENT ON COLUMN staging.wikidata_stadiums.coord IS 'Text like Point(4.298333 50.834167): first the longitude, then the latitude';
COMMENT ON COLUMN staging.wikidata_stadiums."from" IS 'Since when the club plays there. Often empty';
COMMENT ON COLUMN staging.wikidata_stadiums.until IS 'Until when the club played there. Empty when it still does, or when Wikidata does not know';
