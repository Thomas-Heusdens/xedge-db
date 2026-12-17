-- Which club in Wikidata is which team of ours. Written by hand, because the names differ too
-- much to compare them automatically: 'Ath Bilbao' is 'Athletic Club' in Wikidata.
-- The Q-ID is used and not the name, because Wikidata has two clubs called 'FC Augsburg'.
--
-- Five teams are not in the list:
--   - Alverca, AVS, Casa Pia and RAAL La Louviere: not in the stadium files
--   - Belenenses: our matches are from the company that split off in 2018 and left the stadium.
--     The files only have the original club
-- RWD Molenbeek and Seraing have the Q-ID of today's club. The stadium files only have an older
-- club with almost the same name, which no longer exists.

CREATE TABLE staging.wikidata_clubs (
    team_name   text,
    wikidata_id text NOT NULL,
    CONSTRAINT pk_wikidata_clubs_team_name PRIMARY KEY (team_name),
    CONSTRAINT uq_wikidata_clubs_wikidata_id UNIQUE (wikidata_id),
    CONSTRAINT chk_wikidata_clubs_wikidata_id CHECK (wikidata_id ~ '^Q[1-9][0-9]*$')
);

COMMENT ON TABLE staging.wikidata_clubs IS 'Our own list, not delivered by a source, so it does have rules. The import turns it into rows in team_aliases';
COMMENT ON COLUMN staging.wikidata_clubs.team_name IS 'Name in football-data.co.uk, the same as teams.name';
COMMENT ON COLUMN staging.wikidata_clubs.wikidata_id IS 'Q-ID of the club in Wikidata, e.g. Q9617 for Arsenal';

INSERT INTO staging.wikidata_clubs (team_name, wikidata_id)
VALUES
    -- Belgium
    ('Anderlecht', 'Q187528'), ('Antwerp', 'Q732002'), ('Beerschot VA', 'Q2268833'),
    ('Cercle Brugge', 'Q364698'), ('Charleroi', 'Q19585'), ('Club Brugge', 'Q190916'),
    ('Dender', 'Q1065328'), ('Eupen', 'Q1423718'), ('Genk', 'Q216032'),
    ('Gent', 'Q18232'), ('Kortrijk', 'Q618620'), ('Mechelen', 'Q113000'),
    ('Mouscron', 'Q2195773'), ('Oostende', 'Q370206'), ('Oud-Heverlee Leuven', 'Q916199'),
    ('RWD Molenbeek', 'Q20979061'), ('Seraing', 'Q925973'), ('Standard', 'Q190561'),
    ('St. Gilloise', 'Q196160'), ('St Truiden', 'Q138248'), ('Waasland-Beveren', 'Q509170'),
    ('Waregem', 'Q376635'), ('Westerlo', 'Q849544'),

    -- Germany
    ('Augsburg', 'Q15755'), ('Bayern Munich', 'Q15789'), ('Bielefeld', 'Q105844'),
    ('Bochum', 'Q105861'), ('Darmstadt', 'Q479351'), ('Dortmund', 'Q41420'),
    ('Ein Frankfurt', 'Q38245'), ('FC Koln', 'Q104770'), ('Fortuna Dusseldorf', 'Q151747'),
    ('Freiburg', 'Q106394'), ('Greuther Furth', 'Q153539'), ('Hamburg', 'Q51974'),
    ('Heidenheim', 'Q162251'), ('Hertha', 'Q102720'), ('Hoffenheim', 'Q22707'),
    ('Holstein Kiel', 'Q157828'), ('Leverkusen', 'Q104761'), ('M''gladbach', 'Q101959'),
    ('Mainz', 'Q105254'), ('Paderborn', 'Q160532'), ('RB Leipzig', 'Q702455'),
    ('Schalke 04', 'Q32494'), ('St Pauli', 'Q6463'), ('Stuttgart', 'Q4512'),
    ('Union Berlin', 'Q141971'), ('Werder Bremen', 'Q51976'), ('Wolfsburg', 'Q101859'),

    -- England
    ('Arsenal', 'Q9617'), ('Aston Villa', 'Q18711'), ('Bournemouth', 'Q19568'),
    ('Brentford', 'Q19571'), ('Brighton', 'Q19453'), ('Burnley', 'Q19458'),
    ('Chelsea', 'Q9616'), ('Crystal Palace', 'Q19467'), ('Everton', 'Q5794'),
    ('Fulham', 'Q18708'), ('Ipswich', 'Q9653'), ('Leeds', 'Q1128631'),
    ('Leicester', 'Q19481'), ('Liverpool', 'Q1130849'), ('Luton', 'Q18520'),
    ('Man City', 'Q50602'), ('Man United', 'Q18656'), ('Newcastle', 'Q18716'),
    ('Norwich', 'Q18721'), ('Nott''m Forest', 'Q19490'), ('Sheffield United', 'Q19607'),
    ('Southampton', 'Q18732'), ('Sunderland', 'Q18739'), ('Tottenham', 'Q18741'),
    ('Watford', 'Q2714'), ('West Brom', 'Q18744'), ('West Ham', 'Q18747'),
    ('Wolves', 'Q19500'),

    -- France
    ('Ajaccio', 'Q270051'), ('Amiens', 'Q866884'), ('Angers', 'Q845137'),
    ('Auxerre', 'Q182876'), ('Bordeaux', 'Q172476'), ('Brest', 'Q218372'),
    ('Clermont', 'Q870182'), ('Dijon', 'Q503317'), ('Le Havre', 'Q328658'),
    ('Lens', 'Q191843'), ('Lille', 'Q19516'), ('Lorient', 'Q48911'),
    ('Lyon', 'Q704'), ('Marseille', 'Q132885'), ('Metz', 'Q221525'),
    ('Monaco', 'Q180305'), ('Montpellier', 'Q19513'), ('Nantes', 'Q192071'),
    ('Nice', 'Q185163'), ('Nimes', 'Q730809'), ('Paris FC', 'Q1051013'),
    ('Paris SG', 'Q483020'), ('Reims', 'Q208228'), ('Rennes', 'Q19509'),
    ('St Etienne', 'Q19521'), ('Strasbourg', 'Q126334'), ('Toulouse', 'Q19518'),
    ('Troyes', 'Q501693'),

    -- Italy
    ('Atalanta', 'Q1886'), ('Benevento', 'Q652516'), ('Bologna', 'Q1893'),
    ('Brescia', 'Q6651'), ('Cagliari', 'Q1900'), ('Como', 'Q1120838'),
    ('Cremonese', 'Q759482'), ('Crotone', 'Q6690'), ('Empoli', 'Q6703'),
    ('Fiorentina', 'Q2052'), ('Frosinone', 'Q845043'), ('Genoa', 'Q2074'),
    ('Inter', 'Q631'), ('Juventus', 'Q1422'), ('Lazio', 'Q2609'),
    ('Lecce', 'Q13391'), ('Milan', 'Q1543'), ('Monza', 'Q289482'),
    ('Napoli', 'Q2641'), ('Parma', 'Q2693'), ('Pisa', 'Q289613'),
    ('Roma', 'Q2739'), ('Salernitana', 'Q847587'), ('Sampdoria', 'Q1457'),
    ('Sassuolo', 'Q8603'), ('Spal', 'Q13385'), ('Spezia', 'Q8615'),
    ('Torino', 'Q2768'), ('Udinese', 'Q2798'), ('Venezia', 'Q501245'),
    ('Verona', 'Q8639'),

    -- Netherlands
    ('Ajax', 'Q81888'), ('Almere City', 'Q653119'), ('AZ Alkmaar', 'Q191264'),
    ('Cambuur', 'Q875120'), ('Den Haag', 'Q24904'), ('Excelsior', 'Q370712'),
    ('FC Emmen', 'Q1061627'), ('Feyenoord', 'Q134241'), ('For Sittard', 'Q854167'),
    ('Go Ahead Eagles', 'Q749589'), ('Groningen', 'Q24711'), ('Heerenveen', 'Q200321'),
    ('Heracles', 'Q11961'), ('NAC Breda', 'Q332642'), ('Nijmegen', 'Q318348'),
    ('PSV Eindhoven', 'Q11938'), ('Sparta Rotterdam', 'Q209895'), ('Telstar', 'Q1071713'),
    ('Twente', 'Q19603'), ('Utrecht', 'Q24680'), ('Vitesse', 'Q219233'),
    ('Volendam', 'Q738060'), ('VVV Venlo', 'Q24689'), ('Waalwijk', 'Q24699'),
    ('Willem II', 'Q332664'), ('Zwolle', 'Q269151'),

    -- Portugal
    ('Arouca', 'Q1386869'), ('Aves', 'Q1023163'), ('Benfica', 'Q131499'),
    ('Boavista', 'Q219703'), ('Chaves', 'Q543467'), ('Estoril', 'Q634829'),
    ('Estrela', 'Q838134'), ('Famalicao', 'Q1387105'), ('Farense', 'Q744353'),
    ('Gil Vicente', 'Q926438'), ('Guimaraes', 'Q223450'), ('Maritimo', 'Q216503'),
    ('Moreirense', 'Q1346314'), ('Nacional', 'Q216459'), ('Pacos Ferreira', 'Q371136'),
    ('Portimonense', 'Q621120'), ('Porto', 'Q128446'), ('Rio Ave', 'Q622432'),
    ('Santa Clara', 'Q740637'), ('Setubal', 'Q208585'), ('Sp Braga', 'Q75684'),
    ('Sp Lisbon', 'Q75729'), ('Tondela', 'Q1023227'), ('Vizela', 'Q1387855'),

    -- Spain
    ('Alaves', 'Q223620'), ('Almeria', 'Q10407'), ('Ath Bilbao', 'Q8687'),
    ('Ath Madrid', 'Q8701'), ('Barcelona', 'Q7156'), ('Betis', 'Q8723'),
    ('Cadiz', 'Q460448'), ('Celta', 'Q8749'), ('Eibar', 'Q770740'),
    ('Elche', 'Q10512'), ('Espanol', 'Q8780'), ('Getafe', 'Q8806'),
    ('Girona', 'Q11945'), ('Granada', 'Q8812'), ('Huesca', 'Q11971'),
    ('Las Palmas', 'Q11979'), ('Leganes', 'Q856119'), ('Levante', 'Q8823'),
    ('Mallorca', 'Q8835'), ('Osasuna', 'Q10286'), ('Oviedo', 'Q271574'),
    ('Real Madrid', 'Q8682'), ('Sevilla', 'Q10329'), ('Sociedad', 'Q10315'),
    ('Valencia', 'Q10333'), ('Valladolid', 'Q10319'), ('Vallecano', 'Q10300'),
    ('Villarreal', 'Q12297');
