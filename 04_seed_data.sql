-- =============================================================
-- EpiTrack: Seed / Reference Data
-- File: 04_seed_data.sql
-- =============================================================

-- ─── WHO Regions ─────────────────────────────────────────────
INSERT INTO who_regions (region_code, region_name) VALUES
    ('AFR',  'African Region'),
    ('AMR',  'Region of the Americas'),
    ('SEAR', 'South-East Asia Region'),
    ('EUR',  'European Region'),
    ('EMR',  'Eastern Mediterranean Region'),
    ('WPR',  'Western Pacific Region')
ON CONFLICT DO NOTHING;

-- ─── Countries (sample — Python pipeline fills from WHO GHO) ──
INSERT INTO countries (country_code, country_name, who_region_code, income_group, population) VALUES
    ('USA', 'United States of America', 'AMR',  'High',         331000000),
    ('BRA', 'Brazil',                   'AMR',  'Upper-Middle', 215000000),
    ('COL', 'Colombia',                 'AMR',  'Upper-Middle',  51000000),
    ('MEX', 'Mexico',                   'AMR',  'Upper-Middle', 128000000),
    ('CAN', 'Canada',                   'AMR',  'High',          38000000),
    ('GBR', 'United Kingdom',           'EUR',  'High',          67000000),
    ('DEU', 'Germany',                  'EUR',  'High',          83000000),
    ('FRA', 'France',                   'EUR',  'High',          68000000),
    ('IND', 'India',                    'SEAR', 'Lower-Middle', 1400000000),
    ('BGD', 'Bangladesh',               'SEAR', 'Lower-Middle', 170000000),
    ('IDN', 'Indonesia',                'SEAR', 'Lower-Middle', 275000000),
    ('NGA', 'Nigeria',                  'AFR',  'Lower-Middle', 218000000),
    ('ETH', 'Ethiopia',                 'AFR',  'Low',          120000000),
    ('COD', 'Democratic Republic of Congo', 'AFR', 'Low',       100000000),
    ('KEN', 'Kenya',                    'AFR',  'Lower-Middle',  55000000),
    ('ZAF', 'South Africa',             'AFR',  'Upper-Middle',  60000000),
    ('EGY', 'Egypt',                    'EMR',  'Lower-Middle', 104000000),
    ('SAU', 'Saudi Arabia',             'EMR',  'High',          35000000),
    ('PAK', 'Pakistan',                 'EMR',  'Lower-Middle', 230000000),
    ('CHN', 'China',                    'WPR',  'Upper-Middle', 1400000000),
    ('PHL', 'Philippines',              'WPR',  'Lower-Middle', 115000000),
    ('VNM', 'Viet Nam',                 'WPR',  'Lower-Middle',  98000000),
    ('AUS', 'Australia',                'WPR',  'High',          26000000),
    ('JPN', 'Japan',                    'WPR',  'High',         124000000)
ON CONFLICT DO NOTHING;

-- ─── US States ───────────────────────────────────────────────
INSERT INTO us_states (state_fips, state_name, state_abbr, census_region, population) VALUES
    ('01','Alabama','AL','South',5024279),
    ('02','Alaska','AK','West',733391),
    ('04','Arizona','AZ','West',7151502),
    ('05','Arkansas','AR','South',3011524),
    ('06','California','CA','West',39538223),
    ('08','Colorado','CO','West',5773714),
    ('09','Connecticut','CT','Northeast',3605944),
    ('10','Delaware','DE','South',989948),
    ('11','District of Columbia','DC','South',689545),
    ('12','Florida','FL','South',21538187),
    ('13','Georgia','GA','South',10711908),
    ('15','Hawaii','HI','West',1455271),
    ('16','Idaho','ID','West',1839106),
    ('17','Illinois','IL','Midwest',12812508),
    ('18','Indiana','IN','Midwest',6785528),
    ('19','Iowa','IA','Midwest',3190369),
    ('20','Kansas','KS','Midwest',2937880),
    ('21','Kentucky','KY','South',4505836),
    ('22','Louisiana','LA','South',4657757),
    ('23','Maine','ME','Northeast',1362359),
    ('24','Maryland','MD','South',6177224),
    ('25','Massachusetts','MA','Northeast',7029917),
    ('26','Michigan','MI','Midwest',10077331),
    ('27','Minnesota','MN','Midwest',5706494),
    ('28','Mississippi','MS','South',2961279),
    ('29','Missouri','MO','Midwest',6154913),
    ('30','Montana','MT','West',1084225),
    ('31','Nebraska','NE','Midwest',1961504),
    ('32','Nevada','NV','West',3104614),
    ('33','New Hampshire','NH','Northeast',1377529),
    ('34','New Jersey','NJ','Northeast',9288994),
    ('35','New Mexico','NM','West',2117522),
    ('36','New York','NY','Northeast',20201249),
    ('37','North Carolina','NC','South',10439388),
    ('38','North Dakota','ND','Midwest',779094),
    ('39','Ohio','OH','Midwest',11799448),
    ('40','Oklahoma','OK','South',3959353),
    ('41','Oregon','OR','West',4237256),
    ('42','Pennsylvania','PA','Northeast',13002700),
    ('44','Rhode Island','RI','Northeast',1097379),
    ('45','South Carolina','SC','South',5118425),
    ('46','South Dakota','SD','Midwest',886667),
    ('47','Tennessee','TN','South',6910840),
    ('48','Texas','TX','South',29145505),
    ('49','Utah','UT','West',3271616),
    ('50','Vermont','VT','Northeast',643077),
    ('51','Virginia','VA','South',8631393),
    ('53','Washington','WA','West',7705281),
    ('54','West Virginia','WV','South',1793716),
    ('55','Wisconsin','WI','Midwest',5893718),
    ('56','Wyoming','WY','West',576851)
ON CONFLICT DO NOTHING;

-- ─── Disease Categories ───────────────────────────────────────
INSERT INTO disease_categories (category_name, description) VALUES
    ('Respiratory',      'Diseases primarily affecting the respiratory tract'),
    ('Vector-borne',     'Diseases transmitted by arthropod vectors (mosquito, tick, etc.)'),
    ('Waterborne',       'Diseases spread through contaminated water sources'),
    ('Sexually Transmitted', 'Diseases spread primarily through sexual contact'),
    ('Vaccine-preventable', 'Diseases with effective licensed vaccines'),
    ('Hemorrhagic Fever', 'Viral hemorrhagic fevers with high case fatality'),
    ('Zoonotic',         'Diseases that can transmit from animals to humans'),
    ('Enteric',          'Gastrointestinal diseases and foodborne illness')
ON CONFLICT DO NOTHING;

-- ─── Diseases ─────────────────────────────────────────────────
INSERT INTO diseases (disease_name, icd10_code, who_indicator_code, cdc_nndss_code,
                      category_id, transmission_route, is_notifiable_us,
                      is_pandemic_threat, r0_low, r0_high,
                      incubation_days_min, incubation_days_max, case_fatality_rate)
VALUES
    ('Tuberculosis (TB)', 'A15', 'MDG_0000000017', 'TB',
     1, 'Airborne', TRUE, TRUE, 1.0, 3.5, 14, 84, 0.0500),

    ('Malaria', 'B50', 'MALARIA_EST_INCIDENCE', 'MALARIA',
     2, 'Vector (Anopheles mosquito)', FALSE, TRUE, 1.0, 3.0, 7, 30, 0.0020),

    ('HIV/AIDS', 'B20', 'HIV_0000000001', 'HIV',
     4, 'Sexual / Bloodborne', TRUE, TRUE, 2.0, 5.0, 14, 28, 0.3500),

    ('Cholera', 'A00', 'WHS3_51', 'CHOLERA',
     3, 'Fecal-oral / Waterborne', FALSE, TRUE, 2.5, 5.0, 1, 5, 0.0100),

    ('Measles', 'B05', 'WHS3_43', 'MEASLES',
     5, 'Airborne / Droplet', TRUE, TRUE, 12.0, 18.0, 7, 21, 0.0010),

    ('Influenza A', 'J09', NULL, 'INFLUENZA',
     1, 'Droplet / Contact', TRUE, TRUE, 1.2, 2.5, 1, 4, 0.0010),

    ('COVID-19', 'U07.1', NULL, 'COVID',
     1, 'Airborne / Droplet', TRUE, TRUE, 2.5, 6.0, 2, 14, 0.0150),

    ('Dengue Fever', 'A90', NULL, 'DENGUE',
     2, 'Vector (Aedes mosquito)', FALSE, TRUE, 1.3, 6.3, 4, 10, 0.0025),

    ('Mpox', 'B04', NULL, 'MPOX',
     7, 'Direct Contact / Droplet', TRUE, TRUE, 1.1, 2.4, 5, 21, 0.0370),

    ('Pertussis (Whooping Cough)', 'A37', 'WHS3_48', 'PERTUSSIS',
     5, 'Airborne / Droplet', TRUE, FALSE, 5.5, 17.0, 7, 20, 0.0001),

    ('Gonorrhea', 'A54', NULL, 'GONORRHEA',
     4, 'Sexual contact', TRUE, FALSE, NULL, NULL, 1, 14, 0.0000),

    ('Syphilis', 'A51', NULL, 'SYPHILIS',
     4, 'Sexual contact / Vertical', TRUE, FALSE, NULL, NULL, 10, 90, 0.0100),

    ('Ebola Virus Disease', 'A98.4', NULL, 'EBOLA',
     6, 'Direct contact with bodily fluids', FALSE, TRUE, 1.5, 2.5, 2, 21, 0.5000),

    ('Meningococcal Disease', 'A39', 'WHS3_53', 'MENING',
     5, 'Droplet / Contact', TRUE, FALSE, 1.0, 2.0, 2, 10, 0.1000),

    ('Typhoid Fever', 'A01.0', 'WHS3_52', 'TYPHOID',
     8, 'Fecal-oral / Waterborne', FALSE, FALSE, 1.0, 6.0, 7, 21, 0.0100),

    ('Hepatitis A', 'B15', NULL, 'HEPA',
     8, 'Fecal-oral / Waterborne', TRUE, FALSE, 1.5, 4.0, 15, 50, 0.0020),

    ('Lyme Disease', 'A69.2', NULL, 'LYME',
     2, 'Vector (Ixodes tick)', TRUE, FALSE, NULL, NULL, 3, 30, 0.0000),

    ('Salmonellosis', 'A02', NULL, 'SALMONELLA',
     8, 'Foodborne / Fecal-oral', TRUE, FALSE, NULL, NULL, 1, 3, 0.0010),

    ('MERS-CoV', 'U07.2', NULL, NULL,
     7, 'Droplet / Zoonotic (camel)', FALSE, TRUE, 0.5, 0.9, 2, 14, 0.3500),

    ('Zika Virus Disease', 'A92.5', NULL, 'ZIKA',
     2, 'Vector (Aedes) / Sexual', FALSE, FALSE, 1.5, 6.6, 3, 14, 0.0001)
ON CONFLICT DO NOTHING;

-- ─── Sample Alert Thresholds ──────────────────────────────────
-- These fire the auto-alert trigger when surveillance data is inserted
INSERT INTO alert_thresholds
    (disease_id, threshold_type, weekly_case_floor, percent_increase, baseline_weeks)
SELECT d.disease_id, 'Outbreak', 50, 100.0, 4
FROM diseases d WHERE d.disease_name LIKE '%Influenza%'
ON CONFLICT DO NOTHING;

INSERT INTO alert_thresholds
    (disease_id, threshold_type, weekly_case_floor, percent_increase, baseline_weeks)
SELECT d.disease_id, 'Alert', 10, 200.0, 6
FROM diseases d WHERE d.disease_name IN ('Measles', 'Pertussis (Whooping Cough)')
ON CONFLICT DO NOTHING;

INSERT INTO alert_thresholds
    (disease_id, threshold_type, weekly_case_floor, percent_increase, baseline_weeks)
SELECT d.disease_id, 'Epidemic', 5, 500.0, 8
FROM diseases d WHERE d.disease_name IN ('Mpox', 'Ebola Virus Disease', 'Meningococcal Disease')
ON CONFLICT DO NOTHING;
