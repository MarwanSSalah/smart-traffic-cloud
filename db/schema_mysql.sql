-- Smart City Traffic: MySQL schema (run once from the jump server)
CREATE DATABASE IF NOT EXISTS traffic;
USE traffic;

CREATE TABLE IF NOT EXISTS vehicles (
  plate        VARCHAR(16)  PRIMARY KEY,
  owner_name   VARCHAR(80)  NOT NULL,
  owner_email  VARCHAR(120) NOT NULL,
  owner_phone  VARCHAR(20)  NOT NULL,
  model        VARCHAR(60)
);

CREATE TABLE IF NOT EXISTS violations (
  id            VARCHAR(40)  PRIMARY KEY,
  camera_id     VARCHAR(40)  NOT NULL,
  intersection  VARCHAR(80)  NOT NULL,
  plate         VARCHAR(16)  NOT NULL,
  vtype         VARCHAR(20)  NOT NULL,
  speed         INT,
  speed_limit   INT,
  evidence_key  VARCHAR(200),
  received_at   VARCHAR(32)  NOT NULL,
  encrypted     INT          DEFAULT 0
);

CREATE TABLE IF NOT EXISTS tickets (
  id            VARCHAR(40)  PRIMARY KEY,
  violation_id  VARCHAR(40)  NOT NULL UNIQUE,
  plate         VARCHAR(16)  NOT NULL,
  owner_name    VARCHAR(80),
  fine_egp      INT          NOT NULL,
  status        VARCHAR(30)  NOT NULL,
  issued_at     VARCHAR(32)  NOT NULL,
  processed_by  VARCHAR(80)
);

INSERT IGNORE INTO vehicles (plate, owner_name, owner_email, owner_phone, model) VALUES
('LDM 1791','Mahmoud Adel','mahmoud.adel13@example.com','+201059081935','Peugeot 301'),
('ARH 1614','Mahmoud Kamal','mahmoud.kamal54@example.com','+201019375836','Nissan Sunny'),
('BRM 1968','Dina Ali','dina.ali29@example.com','+201094641177','Peugeot 301'),
('ASS 7499','Mohamed Mahmoud','mohamed.mahmoud6@example.com','+201084714297','Kia Cerato'),
('KMD 9858','Omar Samir','omar.samir40@example.com','+201085196458','Kia Cerato'),
('BSS 4078','Salma Ali','salma.ali71@example.com','+201018427393','Peugeot 301'),
('ASH 9133','Mona Kamal','mona.kamal41@example.com','+201072492024','Peugeot 301'),
('NLK 5070','Mostafa Mahmoud','mostafa.mahmoud11@example.com','+201087097845','Chevrolet Optra'),
('RNL 8353','Tarek Samir','tarek.samir10@example.com','+201025846520','BYD F3'),
('MDL 3490','Yara Kamal','yara.kamal6@example.com','+201099686414','Toyota Corolla'),
('RSL 6572','Salma Samir','salma.samir64@example.com','+201087832216','Skoda Octavia'),
('BBK 8767','Mahmoud Hassan','mahmoud.hassan94@example.com','+201051554798','Peugeot 301'),
('TNK 7320','Salma Hassan','salma.hassan60@example.com','+201057709585','Kia Cerato'),
('SBN 1965','Karim Salah','karim.salah17@example.com','+201043234300','Renault Logan'),
('MNB 3725','Laila Kamal','laila.kamal71@example.com','+201047290936','Kia Cerato'),
('MRK 7804','Salma Kamal','salma.kamal30@example.com','+201030256261','Toyota Corolla'),
('DDH 4822','Ahmed Nabil','ahmed.nabil76@example.com','+201034473646','Chevrolet Optra'),
('KAD 7864','Mona Fathy','mona.fathy79@example.com','+201086013032','MG 5'),
('DYR 1884','Laila Adel','laila.adel51@example.com','+201063428001','Renault Logan'),
('MBN 7560','Mohamed Mahmoud','mohamed.mahmoud9@example.com','+201038019720','Skoda Octavia'),
('DBL 1861','Omar Hassan','omar.hassan73@example.com','+201030302435','BYD F3'),
('BLS 1417','Mahmoud Mahmoud','mahmoud.mahmoud79@example.com','+201060496650','Kia Cerato'),
('TKL 6966','Yara Ali','yara.ali15@example.com','+201075507385','Skoda Octavia'),
('NNK 2407','Youssef Ali','youssef.ali96@example.com','+201055987803','Chevrolet Optra'),
('NYD 9459','Ahmed Mahmoud','ahmed.mahmoud68@example.com','+201058553593','Kia Cerato'),
('YRA 9652','Tarek Ali','tarek.ali90@example.com','+201045046288','BYD F3'),
('LDL 4650','Mona Adel','mona.adel65@example.com','+201054246886','Nissan Sunny'),
('SHH 7564','Hassan Mahmoud','hassan.mahmoud67@example.com','+201076140059','MG 5'),
('YAA 5577','Yara Salah','yara.salah25@example.com','+201091220385','MG 5'),
('NYL 6974','Mahmoud Mahmoud','mahmoud.mahmoud14@example.com','+201040446731','Skoda Octavia'),
('HLH 8907','Rana Samir','rana.samir1@example.com','+201074353833','MG 5'),
('TBT 2964','Mariam Mahmoud','mariam.mahmoud62@example.com','+201033960779','Renault Logan'),
('TLB 7485','Laila Kamal','laila.kamal96@example.com','+201021397668','Kia Cerato'),
('DDA 3476','Dina Nabil','dina.nabil84@example.com','+201029619183','Peugeot 301'),
('SNT 6741','Youssef Adel','youssef.adel71@example.com','+201027580355','Hyundai Elantra'),
('AYT 2683','Farida Ibrahim','farida.ibrahim56@example.com','+201036146343','Nissan Sunny'),
('AKH 5799','Farida Mahmoud','farida.mahmoud98@example.com','+201088710264','MG 5'),
('KRM 3147','Mohamed Fathy','mohamed.fathy59@example.com','+201098915866','Peugeot 301'),
('RMR 3142','Mona Ibrahim','mona.ibrahim68@example.com','+201078524460','Hyundai Elantra'),
('NDS 1064','Youssef Ibrahim','youssef.ibrahim19@example.com','+201073551145','Peugeot 301');
