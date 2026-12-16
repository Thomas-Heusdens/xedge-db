-- Staging: the CSV files of football-data.co.uk, stored exactly as delivered.
-- Every value is text, so loading never fails on a strange value. Checking and converting
-- happens afterwards, when the rows are moved to the real tables.

CREATE SCHEMA staging;

COMMENT ON SCHEMA staging IS 'Raw source data, kept apart from the real tables in schema public';

-- One column for every column name that occurs in at least one of the files. The names are the
-- names from the CSV. They need double quotes because of the capitals and signs like > and <.
CREATE TABLE staging.football_data (
    -- Where the line comes from. Added while loading, not in the CSV
    start_year  smallint,
    league_code text,
    line_number integer,

    -- Match, score and half-time score
    "Div" text, "Date" text, "Time" text, "HomeTeam" text, "AwayTeam" text,
    "FTHG" text, "FTAG" text, "FTR" text, "HTHG" text, "HTAG" text,
    "HTR" text, "Referee" text,

    -- Statistics: home team first, then away team
    "HS" text, "AS" text, "HST" text, "AST" text,
    "HF" text, "AF" text, "HC" text, "AC" text,
    "HY" text, "AY" text, "HR" text, "AR" text,

    -- Pre-match odds 1X2, per source
    "B365H" text, "B365D" text, "B365A" text,
    "BFDH" text, "BFDD" text, "BFDA" text,
    "BMGMH" text, "BMGMD" text, "BMGMA" text,
    "BVH" text, "BVD" text, "BVA" text,
    "BWH" text, "BWD" text, "BWA" text,
    "CLH" text, "CLD" text, "CLA" text,
    "LBH" text, "LBD" text, "LBA" text,
    "BFH" text, "BFD" text, "BFA" text,
    "IWH" text, "IWD" text, "IWA" text,
    "PSH" text, "PSD" text, "PSA" text,
    "WHH" text, "WHD" text, "WHA" text,
    "1XBH" text, "1XBD" text, "1XBA" text,
    "VCH" text, "VCD" text, "VCA" text,
    "MaxH" text, "MaxD" text, "MaxA" text,
    "AvgH" text, "AvgD" text, "AvgA" text,
    "BFEH" text, "BFED" text, "BFEA" text,

    -- Pre-match odds over/under 2.5 goals
    "B365>2.5" text, "B365<2.5" text,
    "P>2.5" text, "P<2.5" text,
    "Max>2.5" text, "Max<2.5" text,
    "Avg>2.5" text, "Avg<2.5" text,
    "BFE>2.5" text, "BFE<2.5" text,

    -- Pre-match Asian handicap
    "AHh" text,
    "B365AHH" text, "B365AHA" text,
    "PAHH" text, "PAHA" text,
    "MaxAHH" text, "MaxAHA" text,
    "AvgAHH" text, "AvgAHA" text,
    "BFEAHH" text, "BFEAHA" text,

    -- Closing odds 1X2
    "B365CH" text, "B365CD" text, "B365CA" text,
    "BFDCH" text, "BFDCD" text, "BFDCA" text,
    "BMGMCH" text, "BMGMCD" text, "BMGMCA" text,
    "BVCH" text, "BVCD" text, "BVCA" text,
    "BWCH" text, "BWCD" text, "BWCA" text,
    "CLCH" text, "CLCD" text, "CLCA" text,
    "LBCH" text, "LBCD" text, "LBCA" text,
    "BFCH" text, "BFCD" text, "BFCA" text,
    "IWCH" text, "IWCD" text, "IWCA" text,
    "PSCH" text, "PSCD" text, "PSCA" text,
    "WHCH" text, "WHCD" text, "WHCA" text,
    "1XBCH" text, "1XBCD" text, "1XBCA" text,
    "VCCH" text, "VCCD" text, "VCCA" text,
    "MaxCH" text, "MaxCD" text, "MaxCA" text,
    "AvgCH" text, "AvgCD" text, "AvgCA" text,
    "BFECH" text, "BFECD" text, "BFECA" text,

    -- Closing odds over/under 2.5 goals
    "B365C>2.5" text, "B365C<2.5" text,
    "PC>2.5" text, "PC<2.5" text,
    "MaxC>2.5" text, "MaxC<2.5" text,
    "AvgC>2.5" text, "AvgC<2.5" text,
    "BFEC>2.5" text, "BFEC<2.5" text,

    -- Closing Asian handicap
    "AHCh" text,
    "B365CAHH" text, "B365CAHA" text,
    "PCAHH" text, "PCAHA" text,
    "MaxCAHH" text, "MaxCAHA" text,
    "AvgCAHH" text, "AvgCAHA" text,
    "BFECAHH" text, "BFECAHA" text,

    -- Some files end with one or two columns without a name
    unnamed_1 text, unnamed_2 text,

    CONSTRAINT pk_football_data_year_league_line PRIMARY KEY (start_year, league_code, line_number)
);

COMMENT ON TABLE staging.football_data IS 'One row per line of a football-data.co.uk CSV file, all values as text. A column that is not in a file stays NULL';
COMMENT ON COLUMN staging.football_data.start_year IS 'Year in which the season of the file starts: 2019 for the folder 2019-20';
COMMENT ON COLUMN staging.football_data.league_code IS 'Name of the file without .csv, e.g. E0';
COMMENT ON COLUMN staging.football_data.line_number IS 'Line in the CSV file. The header is line 1, so the first match is line 2';

-- Values that the import skipped, so a wrong value never disappears without a trace
CREATE TABLE staging.rejected_values (
    start_year  smallint,
    league_code text,
    line_number integer,
    column_name text,
    value       text NOT NULL,
    CONSTRAINT pk_rejected_values_line_column PRIMARY KEY (start_year, league_code, line_number, column_name),
    -- Loading a file again deletes its old lines, and then also what was rejected in them
    CONSTRAINT fk_rejected_values_line FOREIGN KEY (start_year, league_code, line_number)
        REFERENCES staging.football_data (start_year, league_code, line_number) ON DELETE CASCADE
);

COMMENT ON TABLE staging.rejected_values IS 'Odds that the import skipped because they are not valid, with the exact place in the CSV file';
COMMENT ON COLUMN staging.rejected_values.column_name IS 'Column in the CSV file, e.g. B365CH';
