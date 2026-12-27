-- Data that is easy to damage in a backup.
SET GLOBAL log_bin_trust_function_creators = ON;
SET time_zone = '+00:00';
CREATE DATABASE shop;
CREATE DATABASE `odd names`;
USE shop;
CREATE TABLE customers (
    id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(100) NOT NULL, note TEXT, created TIMESTAMP(6) NULL,
    name_length INT GENERATED ALWAYS AS (CHAR_LENGTH(name)) STORED, KEY customers_name (name(10)), KEY customers_expression ((LOWER(name))));
INSERT INTO customers (name, note, created) VALUES
    ('Asha', 'plain', '2026-01-01 00:00:00.123456'), ('ನಾಗಶ್ರೀ 🍵', 'tab\tnewline\nquote'' "double" \\ backslash', NULL), ('', '\\N', '2038-01-19 03:14:07');
CREATE TABLE files (id INT PRIMARY KEY, body LONGBLOB);
INSERT INTO files VALUES (1, RANDOM_BYTES(1024)), (2, X'00270A0D5C1A22FF'), (3, ''), (4, NULL), (5, REPEAT(RANDOM_BYTES(1024), 2048));
CREATE TABLE numbers (id INT PRIMARY KEY, f FLOAT, d DOUBLE, n DECIMAL(30,10), b BIT(10), j JSON, e ENUM('a','b'), s SET('x','y'), p POINT, y YEAR, t TIME(3));
INSERT INTO numbers VALUES (1, 1.2345678, 0.1, 12345678901234567890.0123456789, b'1010101010', '{"k": [1, 2.5, null, "ಕ"]}', 'b', 'x,y', ST_GeomFromText('POINT(1.5 -2.5)'), 2026, '-12:34:56.789'),
    (2, 16777217, 1.7976931348623157e308, -0.0000000001, b'0', '[]', NULL, '', NULL, NULL, '838:59:59');
CREATE TABLE typed_json (id INT PRIMARY KEY, j JSON); INSERT INTO typed_json VALUES (1, JSON_OBJECT('when', NOW(6), 'price', CAST(1.50 AS DECIMAL(5,2)), 'raw', X'00FF')), (2, NULL), (3, 'null');
CREATE TABLE no_key (v INT); INSERT INTO no_key VALUES (1), (1), (NULL);
CREATE TABLE empty_table (id INT PRIMARY KEY);
CREATE TABLE orders (id INT NOT NULL, customer_id INT, placed DATE NOT NULL, amount DECIMAL(10,2), PRIMARY KEY (id, placed))
    PARTITION BY RANGE (YEAR(placed)) (PARTITION p2025 VALUES LESS THAN (2026), PARTITION later VALUES LESS THAN MAXVALUE);
INSERT INTO orders WITH RECURSIVE n AS (SELECT 1 AS i UNION ALL SELECT i + 1 FROM n WHERE i < 1000) SELECT i, 1 + i % 3, '2025-06-01' + INTERVAL i DAY, i * 1.11 FROM n;
CREATE TABLE payments (id INT AUTO_INCREMENT PRIMARY KEY, customer_id INT NOT NULL, amount DECIMAL(10,2) NOT NULL,
    CONSTRAINT payments_customer FOREIGN KEY (customer_id) REFERENCES customers (id));
INSERT INTO payments (customer_id, amount) VALUES (1, 10), (2, 20);
CREATE TABLE heartbeat (id BIGINT AUTO_INCREMENT PRIMARY KEY, beat DATETIME(6) NOT NULL);
CREATE TABLE `odd names`.`select ``from`` table` (`group` INT PRIMARY KEY, `a b` VARCHAR(10));
INSERT INTO `odd names`.`select ``from`` table` VALUES (1, 'x');
CREATE VIEW totals AS SELECT customer_id, SUM(amount) AS total FROM payments GROUP BY customer_id;
CREATE USER 'shop_owner'@'localhost' ACCOUNT LOCK;
GRANT ALL ON shop.* TO 'shop_owner'@'localhost';
CREATE ROLE shop_reader; GRANT SELECT ON shop.* TO shop_reader;
CREATE USER 'reader'@'%' IDENTIFIED BY 'sample-Password-1' DEFAULT ROLE shop_reader;
CREATE USER 'root'@'localhost' IDENTIFIED BY 'sample-Password-2'; GRANT ALL ON *.* TO 'root'@'localhost' WITH GRANT OPTION;
GRANT PROXY ON ''@'' TO 'root'@'localhost' WITH GRANT OPTION;  -- as on every standard server
DELIMITER $$
CREATE DEFINER = 'shop_owner'@'localhost' PROCEDURE add_payment(IN c INT, IN a DECIMAL(10,2)) BEGIN INSERT INTO payments (customer_id, amount) VALUES (c, a); END$$
CREATE FUNCTION double_it(a INT) RETURNS INT DETERMINISTIC RETURN a * 2$$
CREATE TRIGGER payments_check BEFORE INSERT ON payments FOR EACH ROW BEGIN IF NEW.amount <= 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'bad amount'; END IF; END$$
CREATE EVENT beat ON SCHEDULE EVERY 1 SECOND DO INSERT INTO shop.heartbeat (beat) VALUES (NOW(6))$$
DELIMITER ;
