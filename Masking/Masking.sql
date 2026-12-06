/* ============================================================================
   ЗАДАЧА: Необратимое статическое маскирование данных платежей (JSON в MSSQL)
   ОБЪЕКТЫ:
     - dbo.Test_Json  : исходная таблица с расширенным JSON (MongoDB-обёртки)
     - dbo.CopyJson   : целевая таблица с замаскированными данными и обёртками
   ============================================================================ */

SET NOCOUNT ON;
SET XACT_ABORT ON;

PRINT N'=== [ЭТАП 1] Подготовка схемы и загрузка исходных тестовых данных ===';

DROP TABLE IF EXISTS dbo.CopyJson;
DROP TABLE IF EXISTS dbo.Test_Json;

CREATE TABLE dbo.Test_Json (
    [json] NVARCHAR(MAX) NOT NULL
);

-- Загружаем 2 эталонные записи из ТЗ (дополненные полями со скриншота)
-- и 10 дополнительных записей для полноценной проверки всех 10 правил (включая ~20% инверсию reported)
INSERT INTO dbo.Test_Json ([json])
VALUES
-- Запись 1 (из ТЗ: RESTRICTED -> поддокумент customer_info должен быть удалён)
(N'{
    "card_name": "Mrs. Jane A. Doe",
    "card_num": "1234567890123456",
    "card_expiry": ISODate("2023-08-31T23:59:59Z"),
    "card_sec_code": "123",
    "card_provider_name": "Credit MasterCard Gold",
    "card_type": "CREDIT",
    "transaction_id": "eb1bd77836e8713656d9bf2debba8900",
    "transaction_date": ISODate("2021-01-13T09:32:07Z"),
    "transaction_curncy_code": "GBP",
    "transaction_amount": NumberDecimal("501.98"),
    "settlement_id": "9ccb27aeb8394c2b3547521bcd52a367",
    "settlement_date": ISODate("2021-01-21T14:03:53Z"),
    "settlement_curncy_code": "DKK",
    "settlement_amount": NumberDecimal("4255.16"),
    "reported": false,
    "customer_info": {
        "category": "RESTRICTED",
        "rating": 89,
        "risk": 3,
    },
}'),
-- Запись 2 (из ТЗ: NORMAL -> поддокумент customer_info должен сохраниться)
(N'{
    "card_name": "Jim Smith",
    "card_num": "9876543210987654",
    "card_expiry": ISODate("2022-12-31T23:59:59Z"),
    "card_sec_code": "987",
    "card_provider_name": "Debit Visa Platinum",
    "card_type": "DEBIT",
    "transaction_id": "634c416a6fbcf060bb0ba90c4ad94f60",
    "transaction_date": ISODate("2020-11-24T19:25:57Z"),
    "transaction_curncy_code": "EUR",
    "transaction_amount": NumberDecimal("64.01"),
    "settlement_id": "d53799f94d7ad72f698c5a4f04c031a6",
    "settlement_date": ISODate("2020-12-04T11:51:48Z"),
    "settlement_curncy_code": "USD",
    "settlement_amount": NumberDecimal("76.87"),
    "reported": true,
    "customer_info": {
        "category": "NORMAL",
        "rating": 78,
        "risk": 55,
    },
}'),
-- Запись 3
(N'{
    "card_name": "Dr. Robert E. Vance",
    "card_num": "4532015112830366",
    "card_expiry": ISODate("2024-05-31T23:59:59Z"),
    "card_sec_code": "042",
    "card_provider_name": "Visa Signature",
    "card_type": "CREDIT",
    "transaction_id": "a1b2c3d4e5f60718293a4b5c6d7e8f90",
    "transaction_date": ISODate("2021-03-15T12:10:00Z"),
    "transaction_curncy_code": "USD",
    "transaction_amount": NumberDecimal("1250.00"),
    "settlement_id": "11223344556677889900aabbccddeeff",
    "settlement_date": ISODate("2021-03-17T08:00:00Z"),
    "settlement_curncy_code": "USD",
    "settlement_amount": NumberDecimal("1250.00"),
    "reported": false,
    "customer_info": {
        "category": "RESTRICTED",
        "rating": 95,
        "risk": 1
    }
}'),
-- Запись 4
(N'{
    "card_name": "Elena Petrova",
    "card_num": "5425233430109903",
    "card_expiry": ISODate("2023-11-30T23:59:59Z"),
    "card_sec_code": "815",
    "card_provider_name": "MasterCard World",
    "card_type": "DEBIT",
    "transaction_id": "0f1e2d3c4b5a69788796a5b4c3d2e1f0",
    "transaction_date": ISODate("2020-09-01T00:23:45Z"),
    "transaction_curncy_code": "EUR",
    "transaction_amount": NumberDecimal("49.99"),
    "settlement_id": "ffeeddccbbaa00998877665544332211",
    "settlement_date": ISODate("2018-12-15T07:48:55Z"),
    "settlement_curncy_code": "EUR",
    "settlement_amount": NumberDecimal("49.99"),
    "reported": false,
    "customer_info": {
        "category": "NORMAL",
        "rating": 72,
        "risk": 18
    }
}'),
-- Запись 5
(N'{
    "card_name": "Mr. Charles Xavier",
    "card_num": "3782822463100051",
    "card_expiry": ISODate("2025-01-31T23:59:59Z"),
    "card_sec_code": "909",
    "card_provider_name": "Amex Platinum",
    "card_type": "CREDIT",
    "transaction_id": "99887766554433221100ffeeddccbbaa",
    "transaction_date": ISODate("2021-06-18T23:45:12Z"),
    "transaction_curncy_code": "GBP",
    "transaction_amount": NumberDecimal("310.50"),
    "settlement_id": "1234567890abcdef1234567890abcdef",
    "settlement_date": ISODate("2021-06-20T16:30:00Z"),
    "settlement_curncy_code": "GBP",
    "settlement_amount": NumberDecimal("310.50"),
    "reported": true,
    "customer_info": {
        "category": "VIP",
        "rating": 99,
        "risk": 2
    }
}'),
-- Запись 6
(N'{
    "card_name": "Anna-Maria von Neumann",
    "card_num": "6011111111111117",
    "card_expiry": ISODate("2022-07-31T23:59:59Z"),
    "card_sec_code": "301",
    "card_provider_name": "Discover It",
    "card_type": "CREDIT",
    "transaction_id": "abcdef1234567890abcdef1234567890",
    "transaction_date": ISODate("2020-02-29T14:15:30Z"),
    "transaction_curncy_code": "USD",
    "transaction_amount": NumberDecimal("89.95"),
    "settlement_id": "0987654321fedcba0987654321fedcba",
    "settlement_date": ISODate("2020-03-02T10:12:44Z"),
    "settlement_curncy_code": "USD",
    "settlement_amount": NumberDecimal("89.95"),
    "reported": false,
    "customer_info": {
        "category": "RESTRICTED",
        "rating": 64,
        "risk": 41
    }
}'),
-- Запись 7
(N'{
    "card_name": "Liam O''Connor",
    "card_num": "4916382910472819",
    "card_expiry": ISODate("2024-09-30T23:59:59Z"),
    "card_sec_code": "554",
    "card_provider_name": "Visa Classic",
    "card_type": "DEBIT",
    "transaction_id": "5566778899aabbccddeeff0011223344",
    "transaction_date": ISODate("2021-08-05T04:50:19Z"),
    "transaction_curncy_code": "EUR",
    "transaction_amount": NumberDecimal("19.99"),
    "settlement_id": "4433221100ffeeddccbbaa9988776655",
    "settlement_date": ISODate("2021-08-06T09:11:22Z"),
    "settlement_curncy_code": "EUR",
    "settlement_amount": NumberDecimal("19.99"),
    "reported": false,
    "customer_info": {
        "category": "NORMAL",
        "rating": 81,
        "risk": 12
    }
}'),
-- Запись 8
(N'{
    "card_name": "Prof. Marcus Sterling",
    "card_num": "5105105105105100",
    "card_expiry": ISODate("2023-03-31T23:59:59Z"),
    "card_sec_code": "778",
    "card_provider_name": "MasterCard Gold",
    "card_type": "CREDIT",
    "transaction_id": "778899aabbccddeeff00112233445566",
    "transaction_date": ISODate("2020-12-31T23:30:00Z"),
    "transaction_curncy_code": "GBP",
    "transaction_amount": NumberDecimal("742.10"),
    "settlement_id": "66554433221100ffeeddccbbaa998877",
    "settlement_date": ISODate("2021-01-03T13:45:10Z"),
    "settlement_curncy_code": "GBP",
    "settlement_amount": NumberDecimal("742.10"),
    "reported": true,
    "customer_info": {
        "category": "NORMAL",
        "rating": 88,
        "risk": 9
    }
}'),
-- Запись 9
(N'{
    "card_name": "Sophia Chen",
    "card_num": "4024007109283746",
    "card_expiry": ISODate("2024-12-31T23:59:59Z"),
    "card_sec_code": "612",
    "card_provider_name": "Visa Infinite",
    "card_type": "CREDIT",
    "transaction_id": "2233445566778899aabbccddeeff0011",
    "transaction_date": ISODate("2021-05-11T17:05:43Z"),
    "transaction_curncy_code": "USD",
    "transaction_amount": NumberDecimal("2400.75"),
    "settlement_id": "1100ffeeddccbbaa9988776655443322",
    "settlement_date": ISODate("2021-05-12T18:20:05Z"),
    "settlement_curncy_code": "USD",
    "settlement_amount": NumberDecimal("2400.75"),
    "reported": false,
    "customer_info": {
        "category": "RESTRICTED",
        "rating": 91,
        "risk": 4
    }
}'),
-- Запись 10
(N'{
    "card_name": "Lucas Lindqvist",
    "card_num": "5555555555554444",
    "card_expiry": ISODate("2023-06-30T23:59:59Z"),
    "card_sec_code": "190",
    "card_provider_name": "MasterCard Standard",
    "card_type": "DEBIT",
    "transaction_id": "8899aabbccddeeff0011223344556677",
    "transaction_date": ISODate("2020-07-19T11:11:11Z"),
    "transaction_curncy_code": "SEK",
    "transaction_amount": NumberDecimal("155.40"),
    "settlement_id": "7766554433221100ffeeddccbbaa9988",
    "settlement_date": ISODate("2020-07-21T15:00:00Z"),
    "settlement_curncy_code": "SEK",
    "settlement_amount": NumberDecimal("155.40"),
    "reported": false,
    "customer_info": {
        "category": "NORMAL",
        "rating": 75,
        "risk": 22
    }
}'),
-- Запись 11
(N'{
    "card_name": "Ms. Chloe Dubois",
    "card_num": "4111111111119999",
    "card_expiry": ISODate("2025-04-30T23:59:59Z"),
    "card_sec_code": "483",
    "card_provider_name": "Visa Gold",
    "card_type": "CREDIT",
    "transaction_id": "33445566778899aabbccddeeff001122",
    "transaction_date": ISODate("2021-10-02T08:40:25Z"),
    "transaction_curncy_code": "EUR",
    "transaction_amount": NumberDecimal("412.80"),
    "settlement_id": "221100ffeeddccbbaa99887766554433",
    "settlement_date": ISODate("2021-10-04T12:10:00Z"),
    "settlement_curncy_code": "EUR",
    "settlement_amount": NumberDecimal("412.80"),
    "reported": true,
    "customer_info": {
        "category": "NORMAL",
        "rating": 83,
        "risk": 14
    }
}'),
-- Запись 12
(N'{
    "card_name": "Arthur Pendelton",
    "card_num": "340000000009876",
    "card_expiry": ISODate("2023-10-31T23:59:59Z"),
    "card_sec_code": "267",
    "card_provider_name": "Amex Green",
    "card_type": "CREDIT",
    "transaction_id": "445566778899aabbccddeeff00112233",
    "transaction_date": ISODate("2020-04-14T21:55:03Z"),
    "transaction_curncy_code": "GBP",
    "transaction_amount": NumberDecimal("920.00"),
    "settlement_id": "33221100ffeeddccbbaa998877665544",
    "settlement_date": ISODate("2020-04-16T07:30:15Z"),
    "settlement_curncy_code": "GBP",
    "settlement_amount": NumberDecimal("920.00"),
    "reported": false,
    "customer_info": {
        "category": "NORMAL",
        "rating": 79,
        "risk": 27
    }
}');

PRINT N'Загружено строк в dbo.Test_Json: ' + CAST(@@ROWCOUNT AS NVARCHAR(10));
GO

/* ============================================================================
   ЭТАП 2 (ИСПРАВЛЕННЫЙ): Статическое маскирование -> dbo.CopyJson
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;

PRINT N'=== [ЭТАП 2] Выполнение статического маскирования -> dbo.CopyJson ===';

DROP TABLE IF EXISTS dbo.CopyJson;

DECLARE @CurrentUtc   DATETIME2(3) = SYSUTCDATETIME();
DECLARE @FixedBaseUtc DATETIME2(3) = '2020-04-29T00:00:00.000';

;WITH NormalizedSource AS (
    -- Шаг 2.1: Приводим расширенный синтаксис MongoDB к валидному RFC-8259 JSON
    SELECT
        ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS RowId,
        REPLACE(
            REPLACE(
                REPLACE(
                    REPLACE(
                        REPLACE(
                            REPLACE(
                                REPLACE(
                                    REPLACE(
                                        REPLACE(
                                            REPLACE(
                                                REPLACE(t.[json], CHAR(13), N' '),
                                            CHAR(10), N' '),
                                        CHAR(9), N' '),
                                    N' ', N'<>'),
                                N'><', N''),
                            N'<>', N' '),
                        N', }', N'}'),
                    N',}', N'}'),
                N'ISODate("', N'"'),
            N'NumberDecimal("', N'"'),
        N'")', N'"') AS CleanJson
    FROM dbo.Test_Json AS t
),
ParsedData AS (
    -- Шаг 2.2: Извлекаем типизированные значения через OPENJSON
    SELECT
        s.RowId,
        s.CleanJson,
        j.card_name,
        j.card_num,
        CONVERT(DATETIME2(3), REPLACE(j.card_expiry, 'Z', ''), 127)      AS card_expiry,
        j.card_sec_code,
        j.transaction_id,
        CONVERT(DATETIME2(3), REPLACE(j.transaction_date, 'Z', ''), 127) AS transaction_date,
        CAST(j.transaction_amount AS DECIMAL(18, 2))                     AS transaction_amount,
        CONVERT(DATETIME2(3), REPLACE(j.settlement_date, 'Z', ''), 127)  AS settlement_date,
        j.settlement_amount,
        j.reported,
        j.customer_category
    FROM NormalizedSource AS s
    CROSS APPLY OPENJSON(s.CleanJson) WITH (
        card_name           NVARCHAR(200) '$.card_name',
        card_num            VARCHAR(32)   '$.card_num',
        card_expiry         VARCHAR(50)   '$.card_expiry',
        card_sec_code       VARCHAR(10)   '$.card_sec_code',
        transaction_id      VARCHAR(64)   '$.transaction_id',
        transaction_date    VARCHAR(50)   '$.transaction_date',
        transaction_amount  VARCHAR(50)   '$.transaction_amount',
        settlement_date     VARCHAR(50)   '$.settlement_date',
        settlement_amount   VARCHAR(50)   '$.settlement_amount',
        reported            BIT           '$.reported',
        customer_category   NVARCHAR(50)  '$.customer_info.category'
    ) AS j
),
MaskedValues AS (
    -- Шаг 2.3: Вычисляем замаскированные значения по всем 10 правилам ТЗ
    SELECT
        p.RowId,
        p.CleanJson,

        -- [Правило 1] Случайный 3-значный код безопасности карты
        RIGHT('000' + CAST(r_cvv.rnd % 1000 AS VARCHAR(3)), 3) AS new_card_sec_code,

        -- [Правило 2] Маскировка первых 12 цифр номера карты символами 'X'
        REPLICATE('X', 12) + RIGHT(p.card_num, 4) AS new_card_num,

        -- [Правило 3] Скрытие имени/титула с сохранением только фамилии: 'Mx. Xxx <Фамилия>'
        N'Mx. Xxx ' + RIGHT(TRIM(p.card_name), CHARINDEX(N' ', REVERSE(TRIM(p.card_name)) + N' ') - 1) AS new_card_name,

        -- [Правило 4] Сдвиг transaction_date в пределах [-3600000; +3600000] мс (+/- 1 час)
        DATEADD(
            MILLISECOND,
            CAST((r_tx_dt.rnd % 7200001) - 3600000 AS INT),
            p.transaction_date
        ) AS new_transaction_date,

        -- [Правило 5] Фиксированная дата 29.04.2020 + случайный интервал до 365 дней (секунды + мс)
        DATEADD(
            MILLISECOND,
            CAST(r_settle_dt.rnd % 1000 AS INT),
            DATEADD(SECOND, CAST(r_settle_dt.rnd % 31536001 AS INT), @FixedBaseUtc)
        ) AS new_settlement_date,

        -- [Правило 6] Текущая дата + случайный интервал до 365 дней (секунды + мс)
        DATEADD(
            MILLISECOND,
            CAST(r_exp_dt.rnd % 1000 AS INT),
            DATEADD(SECOND, CAST(r_exp_dt.rnd % 31536001 AS INT), @CurrentUtc)
        ) AS new_card_expiry,

        -- [Правило 7] Изменение суммы транзакции на случайный процент в пределах [-10%; +10%]
        CAST(
            ROUND(
                p.transaction_amount * (1.0 + (((r_amt.rnd % 20001) - 10000) / 100000.0)),
                2
            ) AS DECIMAL(18, 2)
        ) AS new_transaction_amount,

        -- [Правило 8] Инверсия логического поля reported примерно для 20% записей
        CASE
            WHEN (r_rep.rnd % 100) < 20 THEN CAST(1 - p.reported AS BIT)
            ELSE p.reported
        END AS new_reported,

        -- [Правило 9] Полный 16-байтный (32 hex-символа) MD5-хэш от исходного transaction_id
        LOWER(CONVERT(VARCHAR(32), HASHBYTES('MD5', p.transaction_id), 2)) AS new_transaction_id,

        p.settlement_amount,
        p.customer_category
    FROM ParsedData AS p
    CROSS APPLY (SELECT ABS(CAST(CHECKSUM(NEWID()) AS BIGINT)) AS rnd) AS r_cvv
    CROSS APPLY (SELECT ABS(CAST(CHECKSUM(NEWID()) AS BIGINT)) AS rnd) AS r_tx_dt
    CROSS APPLY (SELECT ABS(CAST(CHECKSUM(NEWID()) AS BIGINT)) AS rnd) AS r_settle_dt
    CROSS APPLY (SELECT ABS(CAST(CHECKSUM(NEWID()) AS BIGINT)) AS rnd) AS r_exp_dt
    CROSS APPLY (SELECT ABS(CAST(CHECKSUM(NEWID()) AS BIGINT)) AS rnd) AS r_amt
    CROSS APPLY (SELECT ABS(CAST(CHECKSUM(NEWID()) AS BIGINT)) AS rnd) AS r_rep
),
ModifiedJson AS (
    -- Шаг 2.4: Применяем изменения в JSON через цепочку JSON_MODIFY
    SELECT
        m.RowId,
        JSON_MODIFY(
            JSON_MODIFY(
                JSON_MODIFY(
                    JSON_MODIFY(
                        JSON_MODIFY(
                            JSON_MODIFY(
                                JSON_MODIFY(
                                    JSON_MODIFY(
                                        JSON_MODIFY(
                                            JSON_MODIFY(
                                                CASE
                                                    WHEN m.settlement_amount IS NOT NULL
                                                    THEN JSON_MODIFY(m.CleanJson, '$.settlement_amount', N'__NUMDEC__(' + m.settlement_amount + N')')
                                                    ELSE m.CleanJson
                                                END,
                                                '$.card_sec_code', m.new_card_sec_code
                                            ),
                                            '$.card_num', m.new_card_num
                                        ),
                                        '$.card_name', m.new_card_name
                                    ),
                                    '$.transaction_date', N'__ISODATE__(' + CONVERT(VARCHAR(30), m.new_transaction_date, 127) + N'Z)'
                                ),
                                '$.settlement_date', N'__ISODATE__(' + CONVERT(VARCHAR(30), m.new_settlement_date, 127) + N'Z)'
                            ),
                            '$.card_expiry', N'__ISODATE__(' + CONVERT(VARCHAR(30), m.new_card_expiry, 127) + N'Z)'
                        ),
                        '$.transaction_amount', N'__NUMDEC__(' + CAST(m.new_transaction_amount AS VARCHAR(30)) + N')'
                    ),
                    '$.reported', m.new_reported
                ),
                '$.transaction_id', m.new_transaction_id
            ),
            -- [Правило 10] Удаляем поддокумент customer_info, если category = 'RESTRICTED'
            '$.customer_info',
            CASE WHEN m.customer_category = N'RESTRICTED' THEN NULL ELSE JSON_QUERY(m.CleanJson, '$.customer_info') END
        ) AS MaskedStandardJson
    FROM MaskedValues AS m
)
-- Шаг 2.5: Восстанавливаем обёртки ISODate("...") и NumberDecimal("...") и выгружаем в dbo.CopyJson
SELECT
    REPLACE(
        REPLACE(
            REPLACE(mj.MaskedStandardJson, N'"__ISODATE__(', N'ISODate("'),
        N'"__NUMDEC__(', N'NumberDecimal("'),
    N')"', N'")') AS [json]
INTO dbo.CopyJson
FROM ModifiedJson AS mj
ORDER BY mj.RowId;

PRINT N'Выгружено замаскированных строк в dbo.CopyJson: ' + CAST(@@ROWCOUNT AS NVARCHAR(10));
GO

/* ============================================================================
   ЭТАП 3 (ИСПРАВЛЕННЫЙ): Просмотр результатов и тестирование (12 проверок)
   ============================================================================ */
SET NOCOUNT ON;

PRINT N'=== [ЭТАП 3] Запуск автоматизированных тестов проверки работоспособности ===';

SELECT ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS RowNum, [json] AS MaskedJson
FROM dbo.CopyJson;

DROP TABLE IF EXISTS #TestResults;
CREATE TABLE #TestResults (
    TestId      INT IDENTITY(1,1) PRIMARY KEY,
    RuleName    NVARCHAR(100),
    Status      VARCHAR(10),
    Details     NVARCHAR(500)
);

;WITH SrcNorm AS (
    SELECT
        ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS RowId,
        REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(
            [json], CHAR(13), N' '), CHAR(10), N' '), CHAR(9), N' '),
            N' ', N'<>'), N'><', N''), N'<>', N' '), N', }', N'}'), N',}', N'}'),
            N'ISODate("', N'"'), N'NumberDecimal("', N'"'), N'")', N'"') AS CleanJson
    FROM dbo.Test_Json
),
DstNorm AS (
    SELECT
        ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS RowId,
        [json] AS RawMaskedJson,
        REPLACE(REPLACE(REPLACE([json], N'ISODate("', N'"'), N'NumberDecimal("', N'"'), N'")', N'"') AS CleanJson
    FROM dbo.CopyJson
),
Joined AS (
    SELECT
        s.RowId,
        d.RawMaskedJson,
        JSON_VALUE(s.CleanJson, '$.card_sec_code')                       AS orig_cvv,
        JSON_VALUE(s.CleanJson, '$.card_num')                            AS orig_num,
        JSON_VALUE(s.CleanJson, '$.card_name')                           AS orig_name,
        CONVERT(DATETIME2(3), REPLACE(JSON_VALUE(s.CleanJson, '$.transaction_date'), 'Z', ''), 127) AS orig_tx_dt,
        CAST(JSON_VALUE(s.CleanJson, '$.transaction_amount') AS DECIMAL(18,2)) AS orig_amt,
        CAST(JSON_VALUE(s.CleanJson, '$.reported') AS BIT)               AS orig_rep,
        CAST(JSON_VALUE(s.CleanJson, '$.transaction_id') AS VARCHAR(64)) AS orig_tx_id,
        JSON_VALUE(s.CleanJson, '$.customer_info.category')              AS orig_cat,
        JSON_VALUE(d.CleanJson, '$.card_sec_code')                       AS mask_cvv,
        JSON_VALUE(d.CleanJson, '$.card_num')                            AS mask_num,
        JSON_VALUE(d.CleanJson, '$.card_name')                           AS mask_name,
        CONVERT(DATETIME2(3), REPLACE(JSON_VALUE(d.CleanJson, '$.transaction_date'), 'Z', ''), 127) AS mask_tx_dt,
        CONVERT(DATETIME2(3), REPLACE(JSON_VALUE(d.CleanJson, '$.settlement_date'), 'Z', ''), 127)  AS mask_settle_dt,
        CONVERT(DATETIME2(3), REPLACE(JSON_VALUE(d.CleanJson, '$.card_expiry'), 'Z', ''), 127)      AS mask_exp_dt,
        CAST(JSON_VALUE(d.CleanJson, '$.transaction_amount') AS DECIMAL(18,2)) AS mask_amt,
        CAST(JSON_VALUE(d.CleanJson, '$.reported') AS BIT)               AS mask_rep,
        CAST(JSON_VALUE(d.CleanJson, '$.transaction_id') AS VARCHAR(64)) AS mask_tx_id,
        JSON_QUERY(d.CleanJson, '$.customer_info')                       AS mask_cust_info
    FROM SrcNorm AS s
    FULL OUTER JOIN DstNorm AS d ON s.RowId = d.RowId
)
INSERT INTO #TestResults (RuleName, Status, Details)
SELECT
    N'Тест 0: Целостность количества записей',
    CASE WHEN (SELECT COUNT(*) FROM dbo.Test_Json) = (SELECT COUNT(*) FROM dbo.CopyJson)
              AND SUM(CASE WHEN RowId IS NULL THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Исходных строк: ' + CAST((SELECT COUNT(*) FROM dbo.Test_Json) AS NVARCHAR(10)) +
    N', в CopyJson: ' + CAST((SELECT COUNT(*) FROM dbo.CopyJson) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 1: card_sec_code (3 цифры)',
    CASE WHEN SUM(CASE WHEN mask_cvv NOT LIKE '[0-9][0-9][0-9]' OR LEN(mask_cvv) <> 3 THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Ошибок формата: ' + CAST(SUM(CASE WHEN mask_cvv NOT LIKE '[0-9][0-9][0-9]' OR LEN(mask_cvv) <> 3 THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 2: card_num (маска первых 12 символов)',
    CASE WHEN SUM(CASE WHEN mask_num <> 'XXXXXXXXXXXX' + RIGHT(orig_num, 4) THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Несовпадений шаблона: ' + CAST(SUM(CASE WHEN mask_num <> 'XXXXXXXXXXXX' + RIGHT(orig_num, 4) THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 3: card_name (Mx. Xxx + фамилия)',
    CASE WHEN SUM(CASE WHEN mask_name <> N'Mx. Xxx ' + RIGHT(TRIM(orig_name), CHARINDEX(N' ', REVERSE(TRIM(orig_name)) + N' ') - 1) THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Несовпадений фамилии: ' + CAST(SUM(CASE WHEN mask_name <> N'Mx. Xxx ' + RIGHT(TRIM(orig_name), CHARINDEX(N' ', REVERSE(TRIM(orig_name)) + N' ') - 1) THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 4: transaction_date (сдвиг +/- 1 час)',
    CASE WHEN SUM(CASE WHEN ABS(DATEDIFF(MILLISECOND, orig_tx_dt, mask_tx_dt)) > 3600000 THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Выходов за диапазон +/-1ч: ' + CAST(SUM(CASE WHEN ABS(DATEDIFF(MILLISECOND, orig_tx_dt, mask_tx_dt)) > 3600000 THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 5: settlement_date (29.04.2020 + до 1 года)',
    CASE WHEN SUM(CASE WHEN mask_settle_dt < '2020-04-29T00:00:00' OR mask_settle_dt > '2021-04-29T00:00:01' THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Выходов за [2020-04-29 .. 2021-04-29]: ' + CAST(SUM(CASE WHEN mask_settle_dt < '2020-04-29T00:00:00' OR mask_settle_dt > '2021-04-29T00:00:01' THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 6: card_expiry (текущая дата + до 1 года)',
    CASE WHEN SUM(CASE WHEN mask_exp_dt < DATEADD(MINUTE, -5, SYSUTCDATETIME()) OR mask_exp_dt > DATEADD(DAY, 366, SYSUTCDATETIME()) THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Выходов за [NOW .. NOW+365д]: ' + CAST(SUM(CASE WHEN mask_exp_dt < DATEADD(MINUTE, -5, SYSUTCDATETIME()) OR mask_exp_dt > DATEADD(DAY, 366, SYSUTCDATETIME()) THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 7: transaction_amount (изменение до +/- 10%)',
    CASE WHEN SUM(CASE WHEN ABS(mask_amt - orig_amt) > ROUND(orig_amt * 0.10, 2) + 0.01 THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Выходов за +/-10%: ' + CAST(SUM(CASE WHEN ABS(mask_amt - orig_amt) > ROUND(orig_amt * 0.10, 2) + 0.01 THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 8: reported (вероятностная инверсия ~20%)',
    CASE WHEN SUM(CASE WHEN mask_rep IS NULL THEN 1 ELSE 0 END) = 0 THEN 'PASS' ELSE 'FAIL' END,
    N'Инвертировано записей: ' + CAST(SUM(CASE WHEN orig_rep <> mask_rep THEN 1 ELSE 0 END) AS NVARCHAR(10)) +
    N' из ' + CAST(COUNT(*) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 9: transaction_id (полный MD5 16 байт / 32 hex)',
    CASE WHEN SUM(CASE WHEN mask_tx_id <> LOWER(CONVERT(VARCHAR(32), HASHBYTES('MD5', orig_tx_id), 2))
                         OR LEN(mask_tx_id) <> 32
                         OR mask_tx_id LIKE '%[^0-9a-f]%' THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Несовпадений MD5: ' + CAST(SUM(CASE WHEN mask_tx_id <> LOWER(CONVERT(VARCHAR(32), HASHBYTES('MD5', orig_tx_id), 2)) THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Правило 10: customer_info (удаление RESTRICTED)',
    CASE WHEN SUM(CASE WHEN (orig_cat = N'RESTRICTED' AND mask_cust_info IS NOT NULL)
                         OR (orig_cat <> N'RESTRICTED' AND mask_cust_info IS NULL) THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'RESTRICTED удалено: ' + CAST(SUM(CASE WHEN orig_cat = N'RESTRICTED' AND mask_cust_info IS NULL THEN 1 ELSE 0 END) AS NVARCHAR(10)) +
    N', прочих сохранено: ' + CAST(SUM(CASE WHEN orig_cat <> N'RESTRICTED' AND mask_cust_info IS NOT NULL THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined
UNION ALL
SELECT
    N'Тест 11: Целостность MongoDB-обёрток в CopyJson',
    CASE WHEN SUM(CASE WHEN RawMaskedJson NOT LIKE N'%ISODate("%' OR RawMaskedJson NOT LIKE N'%NumberDecimal("%' THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END,
    N'Строк без обёрток: ' + CAST(SUM(CASE WHEN RawMaskedJson NOT LIKE N'%ISODate("%' OR RawMaskedJson NOT LIKE N'%NumberDecimal("%' THEN 1 ELSE 0 END) AS NVARCHAR(10))
FROM Joined;

SELECT TestId, RuleName, Status, Details
FROM #TestResults
ORDER BY TestId;

IF EXISTS (SELECT 1 FROM #TestResults WHERE Status = 'FAIL')
BEGIN
    THROW 50001, N'ОШИБКА: Один или несколько тестов маскирования завершились со статусом FAIL!', 1;
END
ELSE
BEGIN
    PRINT N'=== УСПЕХ: Все 12 проверок (Тест 0..11) пройдены со статусом PASS ===';
END;

DROP TABLE IF EXISTS #TestResults;
GO