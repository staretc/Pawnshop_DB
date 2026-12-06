/* 0. СБРОС КОНТЕКСТА СЕССИИ И ПРОВЕРКА ПРАВ АДМИНИСТРАТОРА БД */
SET NOCOUNT ON;
GO

BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
GO

IF IS_MEMBER(N'db_owner') <> 1
BEGIN
    THROW 50000, N'Запустите скрипт от имени владельца БД (db_owner) или откройте новое подключение администратора.', 1;
END
GO

/* 1. ОЧИСТКА СУЩЕСТВУЮЩИХ ОБЪЕКТОВ (ДЛЯ ЧИСТОГО ПЕРЕЗАПУСКА) */
IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'CitizensSecurityPolicy' AND schema_id = SCHEMA_ID(N'Security'))
    DROP SECURITY POLICY Security.CitizensSecurityPolicy;
GO

DROP VIEW IF EXISTS dbo.vw_citizens;
DROP FUNCTION IF EXISTS Security.fn_CitizensSelectPredicate;
DROP FUNCTION IF EXISTS Security.fn_CitizensInsertPredicate;
DROP FUNCTION IF EXISTS Security.fn_CitizensUpdatePredicate;
DROP FUNCTION IF EXISTS Security.fn_CitizensDeletePredicate;
DROP PROCEDURE IF EXISTS dbo.usp_SetUserContext;
DROP PROCEDURE IF EXISTS dbo.usp_ClearUserContext;
DROP TABLE IF EXISTS dbo.citizens;
DROP TABLE IF EXISTS dbo.regions;
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'Security')
    EXEC(N'CREATE SCHEMA Security AUTHORIZATION dbo;');
GO

/* 2. СОЗДАНИЕ ТАБЛИЦ (regions, citizens), ПРЕДСТАВЛЕНИЯ И БИЗНЕС-ТРИГГЕРА */
CREATE TABLE dbo.regions
(
    region_id           INT              NOT NULL PRIMARY KEY,
    region_ui           UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_regions_ui DEFAULT (NEWID()),
    region_abbreviation NVARCHAR(20)     NOT NULL,
    region_name         NVARCHAR(100)    NOT NULL,
    stamp               ROWVERSION       NOT NULL
);
GO

CREATE TABLE dbo.citizens
(
    citizen_id                  INT              IDENTITY(1,1) NOT NULL PRIMARY KEY,
    citizen_ui                  UNIQUEIDENTIFIER NOT NULL CONSTRAINT DF_citizens_ui DEFAULT (NEWID()),
    citizen_region_id           INT              NOT NULL CONSTRAINT FK_citizens_regions FOREIGN KEY REFERENCES dbo.regions(region_id),
    citizen_surname             NVARCHAR(100)    NOT NULL,
    citizen_name                NVARCHAR(100)    NOT NULL,
    citizen_patronymic          NVARCHAR(100)    NULL,
    citizen_fio_calc            AS CONCAT_WS(N' ', citizen_surname, citizen_name, citizen_patronymic) PERSISTED,
    citizen_date_birth          DATE             NOT NULL,
    citizen_date_registr        DATE             NOT NULL CONSTRAINT DF_citizens_date_registr DEFAULT (CAST(GETDATE() AS DATE)),
    citizen_date_unregistr      DATE             NULL,
    /* CLS-поля (защищаемые ячейки) */
    citizen_personal_identifier NVARCHAR(50)     NULL,
    citizen_identifier_fio      NVARCHAR(305)    NULL,
    citizen_unregistr_address   NVARCHAR(255)    NULL,
    citizen_home_phone          NVARCHAR(30)     NULL,
    /* Служебные поля для RLS */
    citizen_status              INT              NOT NULL CONSTRAINT DF_citizens_status DEFAULT (1),
    created_by                  SYSNAME          NOT NULL CONSTRAINT DF_citizens_created_by DEFAULT (COALESCE(CAST(SESSION_CONTEXT(N'user_id') AS SYSNAME), USER_NAME())),
    has_personal_identifier     BIT              NOT NULL CONSTRAINT DF_citizens_has_pid DEFAULT (0)
);
GO

CREATE INDEX IX_citizens_region_id ON dbo.citizens(citizen_region_id);
CREATE INDEX IX_citizens_created_by ON dbo.citizens(created_by) INCLUDE (citizen_region_id);
CREATE INDEX IX_citizens_has_pid ON dbo.citizens(has_personal_identifier) WHERE has_personal_identifier = 1;
GO

/* Единая точка доступа приложения: нативное CLS применяется к представлению,
   а нативное RLS автоматически срабатывает на базовой таблице dbo.citizens */
CREATE VIEW dbo.vw_citizens
AS
SELECT
    citizen_id,
    citizen_ui,
    citizen_region_id,
    citizen_surname,
    citizen_name,
    citizen_patronymic,
    citizen_fio_calc,
    citizen_date_birth,
    citizen_date_registr,
    citizen_date_unregistr,
    citizen_personal_identifier,
    citizen_identifier_fio,
    citizen_unregistr_address,
    citizen_home_phone,
    citizen_status,
    created_by
FROM dbo.citizens;
GO

/* Триггер:
   1) Контролирует права на изменение CLS- и служебных столбцов по ролям при INSERT/UPDATE
   2) Синхронизирует citizen_identifier_fio и флаг has_personal_identifier при присвоении PID */
CREATE TRIGGER dbo.trg_Citizens_EnforceRules
ON dbo.citizens
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    /* Исключаем повторное срабатывание при внутреннем обновлении citizen_identifier_fio */
    IF TRIGGER_NESTLEVEL() > 1
        RETURN;

    IF IS_MEMBER(N'db_owner') = 0
    BEGIN
        /* Защита служебных полей от изменения при UPDATE */
        IF EXISTS (SELECT 1 FROM deleted)
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM inserted i
                JOIN deleted d ON i.citizen_id = d.citizen_id
                WHERE i.citizen_ui <> d.citizen_ui
                   OR i.created_by <> d.created_by
                   OR i.has_personal_identifier <> d.has_personal_identifier
            )
            BEGIN
                THROW 50002, N'Запрещено изменять системные атрибуты записи (citizen_ui, created_by).', 1;
            END
        END

        /* Правила CLS на запись для OPERATOR (закрыты все 4 CLS-поля) */
        IF IS_MEMBER(N'Operator') = 1
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM inserted i
                LEFT JOIN deleted d ON i.citizen_id = d.citizen_id
                WHERE ISNULL(i.citizen_personal_identifier, N'') <> ISNULL(d.citizen_personal_identifier, N'')
                   OR ISNULL(i.citizen_identifier_fio, N'') <> ISNULL(d.citizen_identifier_fio, N'')
                   OR ISNULL(i.citizen_unregistr_address, N'') <> ISNULL(d.citizen_unregistr_address, N'')
                   OR ISNULL(i.citizen_home_phone, N'') <> ISNULL(d.citizen_home_phone, N'')
            )
            BEGIN
                THROW 50003, N'Оператору запрещено заполнять или изменять конфиденциальные CLS-поля.', 1;
            END
        END

        /* Правила CLS на запись для REGISTRATOR (закрыт адрес выписки) */
        IF IS_MEMBER(N'Registrator') = 1
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM inserted i
                JOIN deleted d ON i.citizen_id = d.citizen_id
                WHERE ISNULL(i.citizen_unregistr_address, N'') <> ISNULL(d.citizen_unregistr_address, N'')
            )
            BEGIN
                THROW 50004, N'Регистратору запрещено изменять адрес выписки (citizen_unregistr_address).', 1;
            END
        END

        /* Правила CLS на запись для CHIEF (закрыты персональный ID и ФИО по ID) */
        IF IS_MEMBER(N'Chief') = 1
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM inserted i
                JOIN deleted d ON i.citizen_id = d.citizen_id
                WHERE ISNULL(i.citizen_personal_identifier, N'') <> ISNULL(d.citizen_personal_identifier, N'')
                   OR ISNULL(i.citizen_identifier_fio, N'') <> ISNULL(d.citizen_identifier_fio, N'')
            )
            BEGIN
                THROW 50005, N'Начальнику запрещено изменять персональный идентификатор (citizen_personal_identifier).', 1;
            END
        END
    END

    /* Автозаполнение защищённого поля citizen_identifier_fio при присвоении citizen_personal_identifier */
    IF UPDATE(citizen_personal_identifier)
       AND EXISTS (
           SELECT 1
           FROM inserted i
           LEFT JOIN deleted d ON i.citizen_id = d.citizen_id
           WHERE ISNULL(i.citizen_personal_identifier, N'') <> ISNULL(d.citizen_personal_identifier, N'')
              OR d.citizen_id IS NULL
       )
    BEGIN
        UPDATE c
        SET c.citizen_identifier_fio  = CASE 
                                            WHEN i.citizen_personal_identifier IS NOT NULL THEN c.citizen_fio_calc
                                            ELSE NULL 
                                        END,
            c.has_personal_identifier = CASE 
                                            WHEN i.citizen_personal_identifier IS NOT NULL THEN 1
                                            ELSE 0 
                                        END
        FROM dbo.citizens c
        INNER JOIN inserted i ON c.citizen_id = i.citizen_id;
    END
END;
GO

/* 3. ИЕРАРХИЯ РОЛЕЙ И ПОЛЬЗОВАТЕЛЕЙ БД */
DECLARE @Sql NVARCHAR(MAX) = N'';

SELECT @Sql += N'DROP USER ' + QUOTENAME(name) + N';' + CHAR(13)
FROM sys.database_principals
WHERE type = 'S'
  AND name IN (
      N'AppServiceUser', N'UserChief',
      N'UserRegion1Chief', N'UserRegion2Chief', N'UserRegion3Chief',
      N'UserRegion1Operator1', N'UserRegion1Operator2', N'UserRegion2Operator', N'UserRegion3Operator',
      N'UserRegion1Registrator', N'UserRegion2Registrator', N'UserRegion3Registrator',
      N'UserMVD', N'UserMilitary'
  );
EXEC sp_executesql @Sql;

SET @Sql = N'';
SELECT @Sql += N'ALTER ROLE ' + QUOTENAME(r.name) + N' DROP MEMBER ' + QUOTENAME(m.name) + N';' + CHAR(13)
FROM sys.database_role_members drm
JOIN sys.database_principals r ON drm.role_principal_id = r.principal_id
JOIN sys.database_principals m ON drm.member_principal_id = m.principal_id
WHERE r.name IN (
    N'ChiefRegion1', N'ChiefRegion2', N'ChiefRegion3',
    N'OperatorRegion1', N'OperatorRegion2', N'OperatorRegion3',
    N'RegistratorRegion1', N'RegistratorRegion2', N'RegistratorRegion3',
    N'Chief', N'Operator', N'Registrator', N'Subscriber',
    N'MemberRegion1', N'MemberRegion2', N'MemberRegion3'
);
EXEC sp_executesql @Sql;

SET @Sql = N'';
SELECT @Sql += N'DROP ROLE ' + QUOTENAME(name) + N';' + CHAR(13)
FROM sys.database_principals
WHERE type = 'R'
  AND name IN (
      N'ChiefRegion1', N'ChiefRegion2', N'ChiefRegion3',
      N'OperatorRegion1', N'OperatorRegion2', N'OperatorRegion3',
      N'RegistratorRegion1', N'RegistratorRegion2', N'RegistratorRegion3',
      N'Chief', N'Operator', N'Registrator', N'Subscriber',
      N'MemberRegion1', N'MemberRegion2', N'MemberRegion3'
  );
EXEC sp_executesql @Sql;
GO

CREATE ROLE [Chief];
CREATE ROLE [Operator];
CREATE ROLE [Registrator];
CREATE ROLE [Subscriber];

CREATE ROLE [MemberRegion1];
CREATE ROLE [MemberRegion2];
CREATE ROLE [MemberRegion3];

CREATE ROLE [ChiefRegion1];
CREATE ROLE [ChiefRegion2];
CREATE ROLE [ChiefRegion3];

CREATE ROLE [OperatorRegion1];
CREATE ROLE [OperatorRegion2];
CREATE ROLE [OperatorRegion3];

CREATE ROLE [RegistratorRegion1];
CREATE ROLE [RegistratorRegion2];
CREATE ROLE [RegistratorRegion3];
GO

ALTER ROLE [Chief] ADD MEMBER [ChiefRegion1];
ALTER ROLE [MemberRegion1] ADD MEMBER [ChiefRegion1];

ALTER ROLE [Chief] ADD MEMBER [ChiefRegion2];
ALTER ROLE [MemberRegion2] ADD MEMBER [ChiefRegion2];

ALTER ROLE [Chief] ADD MEMBER [ChiefRegion3];
ALTER ROLE [MemberRegion3] ADD MEMBER [ChiefRegion3];

ALTER ROLE [Operator] ADD MEMBER [OperatorRegion1];
ALTER ROLE [MemberRegion1] ADD MEMBER [OperatorRegion1];

ALTER ROLE [Operator] ADD MEMBER [OperatorRegion2];
ALTER ROLE [MemberRegion2] ADD MEMBER [OperatorRegion2];

ALTER ROLE [Operator] ADD MEMBER [OperatorRegion3];
ALTER ROLE [MemberRegion3] ADD MEMBER [OperatorRegion3];

ALTER ROLE [Registrator] ADD MEMBER [RegistratorRegion1];
ALTER ROLE [MemberRegion1] ADD MEMBER [RegistratorRegion1];

ALTER ROLE [Registrator] ADD MEMBER [RegistratorRegion2];
ALTER ROLE [MemberRegion2] ADD MEMBER [RegistratorRegion2];

ALTER ROLE [Registrator] ADD MEMBER [RegistratorRegion3];
ALTER ROLE [MemberRegion3] ADD MEMBER [RegistratorRegion3];
GO

CREATE USER [AppServiceUser] WITHOUT LOGIN;

CREATE USER [UserChief] WITHOUT LOGIN;
ALTER ROLE [Chief] ADD MEMBER [UserChief];

CREATE USER [UserRegion1Chief] WITHOUT LOGIN;
ALTER ROLE [ChiefRegion1] ADD MEMBER [UserRegion1Chief];

CREATE USER [UserRegion2Chief] WITHOUT LOGIN;
ALTER ROLE [ChiefRegion2] ADD MEMBER [UserRegion2Chief];

CREATE USER [UserRegion3Chief] WITHOUT LOGIN;
ALTER ROLE [ChiefRegion3] ADD MEMBER [UserRegion3Chief];

CREATE USER [UserRegion1Operator1] WITHOUT LOGIN;
ALTER ROLE [OperatorRegion1] ADD MEMBER [UserRegion1Operator1];

CREATE USER [UserRegion1Operator2] WITHOUT LOGIN;
ALTER ROLE [OperatorRegion1] ADD MEMBER [UserRegion1Operator2];

CREATE USER [UserRegion2Operator] WITHOUT LOGIN;
ALTER ROLE [OperatorRegion2] ADD MEMBER [UserRegion2Operator];

CREATE USER [UserRegion3Operator] WITHOUT LOGIN;
ALTER ROLE [OperatorRegion3] ADD MEMBER [UserRegion3Operator];

CREATE USER [UserRegion1Registrator] WITHOUT LOGIN;
ALTER ROLE [RegistratorRegion1] ADD MEMBER [UserRegion1Registrator];

CREATE USER [UserRegion2Registrator] WITHOUT LOGIN;
ALTER ROLE [RegistratorRegion2] ADD MEMBER [UserRegion2Registrator];

CREATE USER [UserRegion3Registrator] WITHOUT LOGIN;
ALTER ROLE [RegistratorRegion3] ADD MEMBER [UserRegion3Registrator];

CREATE USER [UserMVD] WITHOUT LOGIN;
ALTER ROLE [Subscriber] ADD MEMBER [UserMVD];

CREATE USER [UserMilitary] WITHOUT LOGIN;
ALTER ROLE [Subscriber] ADD MEMBER [UserMilitary];
GO

/* 4. УПРАВЛЕНИЕ КОНТЕКСТОМ ЕДИНОГО ПОДКЛЮЧЕНИЯ (SESSION_CONTEXT + IMPERSONATE) */
GRANT IMPERSONATE ON USER::[UserChief] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion1Chief] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion2Chief] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion3Chief] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion1Operator1] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion1Operator2] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion2Operator] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion3Operator] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion1Registrator] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion2Registrator] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserRegion3Registrator] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserMVD] TO [AppServiceUser];
GRANT IMPERSONATE ON USER::[UserMilitary] TO [AppServiceUser];
GO

CREATE PROCEDURE dbo.usp_SetUserContext
    @UserName SYSNAME
AS
BEGIN
    SET NOCOUNT ON;

    IF @UserName NOT IN (
        N'UserChief',
        N'UserRegion1Chief', N'UserRegion2Chief', N'UserRegion3Chief',
        N'UserRegion1Operator1', N'UserRegion1Operator2', N'UserRegion2Operator', N'UserRegion3Operator',
        N'UserRegion1Registrator', N'UserRegion2Registrator', N'UserRegion3Registrator',
        N'UserMVD', N'UserMilitary'
    )
    BEGIN
        THROW 50001, N'Недопустимый идентификатор пользователя приложения.', 1;
    END

    EXEC sys.sp_set_session_context @key = N'user_id', @value = @UserName, @read_only = 0;
END;
GO

CREATE PROCEDURE dbo.usp_ClearUserContext
AS
BEGIN
    SET NOCOUNT ON;
    EXEC sys.sp_set_session_context @key = N'user_id', @value = NULL, @read_only = 0;
END;
GO

GRANT EXECUTE ON dbo.usp_SetUserContext TO [AppServiceUser];
GRANT EXECUTE ON dbo.usp_ClearUserContext TO [AppServiceUser];
GO

/* 5. НАТИВНЫЙ CLS НА ПРЕДСТАВЛЕНИИ dbo.vw_citizens */
GRANT SELECT ON dbo.regions TO [Chief], [Operator], [Registrator], [Subscriber];

/* Закрываем прямой доступ к базовой таблице для прикладных ролей */
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.citizens TO [Operator], [Registrator], [Chief], [Subscriber];

/* 5.1. OPERATOR: закрыты все 4 CLS-поля; DELETE запрещён */
GRANT SELECT, INSERT, UPDATE ON dbo.vw_citizens TO [Operator];
DENY SELECT (
    citizen_personal_identifier, citizen_identifier_fio, citizen_unregistr_address, citizen_home_phone
) ON dbo.vw_citizens TO [Operator];
DENY DELETE ON dbo.vw_citizens TO [Operator];

/* 5.2. REGISTRATOR: закрыт только citizen_unregistr_address; INSERT и DELETE запрещены */
GRANT SELECT, UPDATE ON dbo.vw_citizens TO [Registrator];
DENY SELECT (citizen_unregistr_address) ON dbo.vw_citizens TO [Registrator];
DENY INSERT, DELETE ON dbo.vw_citizens TO [Registrator];

/* 5.3. CHIEF: закрыты citizen_personal_identifier и citizen_identifier_fio; INSERT запрещён */
GRANT SELECT, UPDATE, DELETE ON dbo.vw_citizens TO [Chief];
DENY SELECT (citizen_personal_identifier, citizen_identifier_fio) ON dbo.vw_citizens TO [Chief];
DENY INSERT ON dbo.vw_citizens TO [Chief];

/* 5.4. SUBSCRIBER: разрешён только SELECT (из CLS-полей открыт только citizen_personal_identifier) */
GRANT SELECT ON dbo.vw_citizens TO [Subscriber];
DENY SELECT (citizen_identifier_fio, citizen_unregistr_address, citizen_home_phone) ON dbo.vw_citizens TO [Subscriber];
DENY INSERT, UPDATE, DELETE ON dbo.vw_citizens TO [Subscriber];
GO

/* 6. НАТИВНЫЙ RLS (ПОЛИТИКА БЕЗОПАСНОСТИ НА УРОВНЕ СТРОК / ЗАПИСЕЙ) */
CREATE FUNCTION Security.fn_CitizensSelectPredicate
(
    @citizen_region_id       INT,
    @has_personal_identifier BIT,
    @created_by              SYSNAME
)
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
(
    SELECT 1 AS fn_access_result
    WHERE
        IS_MEMBER(N'db_owner') = 1
        OR
        (
            IS_MEMBER(N'Operator') = 1
            AND @created_by = COALESCE(CAST(SESSION_CONTEXT(N'user_id') AS SYSNAME), USER_NAME())
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3)
            )
        )
        OR
        (
            IS_MEMBER(N'Registrator') = 1
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3)
            )
        )
        OR
        (
            IS_MEMBER(N'Chief') = 1
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3) OR
                (
                    IS_MEMBER(N'MemberRegion1') = 0
                    AND IS_MEMBER(N'MemberRegion2') = 0
                    AND IS_MEMBER(N'MemberRegion3') = 0
                    AND @citizen_region_id IN (1, 2, 3)
                )
            )
        )
        OR
        (
            IS_MEMBER(N'Subscriber') = 1
            AND @has_personal_identifier = 1
        )
);
GO

CREATE FUNCTION Security.fn_CitizensInsertPredicate
(
    @citizen_region_id INT,
    @created_by        SYSNAME
)
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
(
    SELECT 1 AS fn_access_result
    WHERE
        IS_MEMBER(N'db_owner') = 1
        OR
        (
            IS_MEMBER(N'Operator') = 1
            AND @created_by = COALESCE(CAST(SESSION_CONTEXT(N'user_id') AS SYSNAME), USER_NAME())
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3)
            )
        )
);
GO

CREATE FUNCTION Security.fn_CitizensUpdatePredicate
(
    @citizen_region_id INT,
    @created_by        SYSNAME
)
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
(
    SELECT 1 AS fn_access_result
    WHERE
        IS_MEMBER(N'db_owner') = 1
        OR
        (
            IS_MEMBER(N'Operator') = 1
            AND @created_by = COALESCE(CAST(SESSION_CONTEXT(N'user_id') AS SYSNAME), USER_NAME())
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3)
            )
        )
        OR
        (
            IS_MEMBER(N'Registrator') = 1
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3)
            )
        )
        OR
        (
            IS_MEMBER(N'Chief') = 1
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3) OR
                (
                    IS_MEMBER(N'MemberRegion1') = 0
                    AND IS_MEMBER(N'MemberRegion2') = 0
                    AND IS_MEMBER(N'MemberRegion3') = 0
                    AND @citizen_region_id IN (1, 2, 3)
                )
            )
        )
);
GO

CREATE FUNCTION Security.fn_CitizensDeletePredicate
(
    @citizen_region_id INT
)
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
(
    SELECT 1 AS fn_access_result
    WHERE
        IS_MEMBER(N'db_owner') = 1
        OR
        (
            IS_MEMBER(N'Chief') = 1
            AND (
                (IS_MEMBER(N'MemberRegion1') = 1 AND @citizen_region_id = 1) OR
                (IS_MEMBER(N'MemberRegion2') = 1 AND @citizen_region_id = 2) OR
                (IS_MEMBER(N'MemberRegion3') = 1 AND @citizen_region_id = 3) OR
                (
                    IS_MEMBER(N'MemberRegion1') = 0
                    AND IS_MEMBER(N'MemberRegion2') = 0
                    AND IS_MEMBER(N'MemberRegion3') = 0
                    AND @citizen_region_id IN (1, 2, 3)
                )
            )
        )
);
GO

CREATE SECURITY POLICY Security.CitizensSecurityPolicy
    ADD FILTER PREDICATE Security.fn_CitizensSelectPredicate(citizen_region_id, has_personal_identifier, created_by)
        ON dbo.citizens,
    ADD BLOCK PREDICATE Security.fn_CitizensInsertPredicate(citizen_region_id, created_by)
        ON dbo.citizens AFTER INSERT,
    ADD BLOCK PREDICATE Security.fn_CitizensUpdatePredicate(citizen_region_id, created_by)
        ON dbo.citizens BEFORE UPDATE,
    ADD BLOCK PREDICATE Security.fn_CitizensUpdatePredicate(citizen_region_id, created_by)
        ON dbo.citizens AFTER UPDATE,
    ADD BLOCK PREDICATE Security.fn_CitizensDeletePredicate(citizen_region_id)
        ON dbo.citizens BEFORE DELETE
WITH (STATE = ON, SCHEMABINDING = ON);
GO

/* 7. АВТОНОМНЫЕ ТЕСТОВЫЕ БЛОКИ (МОЖНО ЗАПУСКАТЬ ПО ОДНОМУ ЧЕРЕЗ ВЫДЕЛЕНИЕ + F5) */

/* БЛОК 7.0: Сброс и наполнение эталонных тестовых данных (от имени db_owner) */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DELETE FROM dbo.citizens;
DELETE FROM dbo.regions;

INSERT INTO dbo.regions (region_id, region_abbreviation, region_name)
VALUES 
    (1, N'ЦЕНТР', N'Центральный район'),
    (2, N'СЕВ',   N'Северный район'),
    (3, N'ЮГ',    N'Южный район');

INSERT INTO dbo.citizens (citizen_region_id, citizen_surname, citizen_name, citizen_patronymic, citizen_date_birth, created_by)
VALUES 
    (1, N'Иванов',  N'Иван',  N'Иванович',   '1985-04-12', N'UserRegion1Operator1'),
    (1, N'Петрова', N'Анна',  N'Сергеевна',  '1990-08-23', N'UserRegion1Operator1'),
    (1, N'Сидоров', N'Пётр',  N'Алексеевич', '1978-11-05', N'UserRegion1Operator2'),
    (2, N'Смирнов', N'Олег',  N'Викторович', '1992-02-19', N'UserRegion2Operator');

SELECT N'Эталонные данные загружены' AS Status, COUNT(*) AS TotalRows FROM dbo.citizens;
GO

/* БЛОК 7.1: Оператор 1 (Район 1) — ввод своих записей, блокировка чужого района и CLS */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserRegion1Operator1';
EXECUTE AS USER = N'UserRegion1Operator1' WITH COOKIE INTO @Cookie;

/* Вставка новой записи в свой район */
INSERT INTO dbo.vw_citizens (citizen_region_id, citizen_surname, citizen_name, citizen_patronymic, citizen_date_birth, created_by)
VALUES (1, N'Козлов', N'Дмитрий', N'Игоревич', '1995-06-10', 'UserRegion1Operator2');

/* Видит только свои записи (Иванов, Петрова, Козлов), но НЕ Сидорова и НЕ Смирнова */
SELECT N'Оператор 1 (Район 1)' AS TestCase, citizen_id, citizen_region_id, citizen_fio_calc, created_by
FROM dbo.vw_citizens;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* Проверка запрета вставки в чужой район */
BEGIN TRY
    INSERT INTO dbo.vw_citizens (citizen_region_id, citizen_surname, citizen_name, citizen_date_birth)
    VALUES (2, N'Чужой', N'Район', '2000-01-01');
END TRY
BEGIN CATCH
    PRINT N'[OK] Оператор 1 заблокирован при попытке вставки в Район 2: ' + ERROR_MESSAGE();
END CATCH;

/* Проверка запрета заполнения CLS-поля при вставке */
BEGIN TRY
    INSERT INTO dbo.vw_citizens (citizen_region_id, citizen_surname, citizen_name, citizen_date_birth, citizen_home_phone)
    VALUES (1, N'Тест', N'Телефон', '2000-01-01', N'+79990000000');
END TRY
BEGIN CATCH
    PRINT N'[OK] Оператор 1 заблокирован при вставке CLS-поля: ' + ERROR_MESSAGE();
END CATCH;

/* Проверка запрета чтения CLS-поля */
BEGIN TRY
    EXEC(N'SELECT citizen_personal_identifier FROM dbo.vw_citizens;');
END TRY
BEGIN CATCH
    PRINT N'[OK] Оператор 1 заблокирован при чтении CLS-поля: ' + ERROR_MESSAGE();
END CATCH;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* БЛОК 7.2: Оператор 2 (Район 1) — видит только свою запись (изоляция OWNER) */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserRegion1Operator2';
EXECUTE AS USER = N'UserRegion1Operator2' WITH COOKIE INTO @Cookie;

SELECT N'Оператор 2 (Район 1)' AS TestCase, citizen_id, citizen_region_id, citizen_fio_calc, created_by
FROM dbo.vw_citizens;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* БЛОК 7.3: Оператор Района 2 — видит только записи Района 2 */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserRegion2Operator';
EXECUTE AS USER = N'UserRegion2Operator' WITH COOKIE INTO @Cookie;

SELECT N'Оператор (Район 2)' AS TestCase, citizen_id, citizen_region_id, citizen_fio_calc, created_by
FROM dbo.vw_citizens;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* БЛОК 7.4: Регистратор (Район 1) — присвоение PID, триггер ФИО, запрет адреса выписки */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserRegion1Registrator';
EXECUTE AS USER = N'UserRegion1Registrator' WITH COOKIE INTO @Cookie;

UPDATE dbo.vw_citizens
SET citizen_personal_identifier = N'PID-7701-0001',
    citizen_home_phone = N'+7 (495) 111-22-33'
WHERE citizen_surname = N'Иванов';

SELECT N'Регистратор (Район 1)' AS TestCase,
       citizen_id, citizen_region_id, citizen_fio_calc,
       citizen_personal_identifier, citizen_identifier_fio, citizen_home_phone
FROM dbo.vw_citizens;

BEGIN TRY
    EXEC(N'SELECT citizen_unregistr_address FROM dbo.vw_citizens;');
END TRY
BEGIN CATCH
    PRINT N'[OK] Регистратор заблокирован при чтении citizen_unregistr_address: ' + ERROR_MESSAGE();
END CATCH;

BEGIN TRY
    UPDATE dbo.vw_citizens SET citizen_unregistr_address = N'Попытка обхода' WHERE citizen_surname = N'Иванов';
END TRY
BEGIN CATCH
    PRINT N'[OK] Регистратор заблокирован при изменении citizen_unregistr_address: ' + ERROR_MESSAGE();
END CATCH;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* БЛОК 7.5: Начальник (Район 1) — заполнение адреса выписки, запрет PID */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserRegion1Chief';
EXECUTE AS USER = N'UserRegion1Chief' WITH COOKIE INTO @Cookie;

UPDATE dbo.vw_citizens
SET citizen_date_unregistr = CAST(GETDATE() AS DATE),
    citizen_unregistr_address = N'г. Москва, ул. Тверская, д. 10'
WHERE citizen_surname = N'Смирнов';

SELECT N'Начальник (Район 1)' AS TestCase,
       citizen_id, citizen_region_id, citizen_fio_calc,
       citizen_unregistr_address, citizen_home_phone
FROM dbo.vw_citizens;

BEGIN TRY
    EXEC(N'SELECT citizen_personal_identifier FROM dbo.vw_citizens;');
END TRY
BEGIN CATCH
    PRINT N'[OK] Начальник заблокирован при чтении citizen_personal_identifier: ' + ERROR_MESSAGE();
END CATCH;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* БЛОК 7.6: Городской контролирующий орган (UserChief) — все районы (1, 2, 3) */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserChief';
EXECUTE AS USER = N'UserChief' WITH COOKIE INTO @Cookie;

SELECT N'Городской контроль (UserChief)' AS TestCase,
       citizen_id, citizen_region_id, citizen_fio_calc,
       citizen_unregistr_address, citizen_home_phone
FROM dbo.vw_citizens;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO

/* БЛОК 7.7: Ведомство МВД (UserMVD / Subscriber) — только записи с присвоенным PID */
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;
BEGIN TRY REVERT; END TRY BEGIN CATCH END CATCH;

DECLARE @Cookie VARBINARY(8000);
EXECUTE AS USER = N'AppServiceUser';
EXEC dbo.usp_SetUserContext @UserName = N'UserMVD';
EXECUTE AS USER = N'UserMVD' WITH COOKIE INTO @Cookie;

SELECT N'МВД' AS TestCase,
       citizen_id, citizen_region_id, citizen_fio_calc, citizen_personal_identifier
FROM dbo.vw_citizens;

BEGIN TRY
    EXEC(N'SELECT citizen_home_phone FROM dbo.vw_citizens;');
END TRY
BEGIN CATCH
    PRINT N'[OK] МВД заблокировано при чтении citizen_home_phone: ' + ERROR_MESSAGE();
END CATCH;

REVERT WITH COOKIE = @Cookie;
EXEC dbo.usp_ClearUserContext;
REVERT;
GO