/* ============================================================================
   БЛОК 1. Создание БД DBServerv, логина TestAdmin и таблицы LogAuditTestAdmin
   ============================================================================ */
USE master;
GO

-- Создаём базу данных DBServerv, если она ещё не создана
IF DB_ID(N'DBServerv') IS NULL
BEGIN
    CREATE DATABASE DBServerv;
END
GO

-- Создаём логин TestAdmin для тестирования (если отсутствует)
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'TestAdmin')
BEGIN
    CREATE LOGIN TestAdmin WITH PASSWORD = N'TestAdminP@ss123!', CHECK_POLICY = OFF;
END
GO

USE DBServerv;
GO

-- Создаём пользователя TestAdmin в БД DBServerv (права на таблицу аудита ему НЕ даём)
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'TestAdmin')
BEGIN
    CREATE USER TestAdmin FOR LOGIN TestAdmin;
END
GO

-- Создаём таблицу для фиксации неудачных попыток входа пользователя TestAdmin
IF OBJECT_ID(N'dbo.LogAuditTestAdmin', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.LogAuditTestAdmin (
        AuditID       INT IDENTITY(1,1) PRIMARY KEY,
        AttemptTime   DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME(), -- Дата и время попытки входа
        LoginName     SYSNAME       NOT NULL,                       -- Имя логина (TestAdmin)
        ServerName    SYSNAME       NOT NULL,                       -- Имя целевого сервера
        HostName      NVARCHAR(128) NULL,                           -- Имя клиентского ПК (PCXXX-YY)
        ClientIP      VARCHAR(48)   NULL,                           -- IP-адрес клиента
        AppName       NVARCHAR(128) NULL,                           -- Клиентское приложение (SSMS и т.д.)
        DenialReason  NVARCHAR(500) NOT NULL                        -- Причина отказа в подключении
    );
END
GO

/* ============================================================================
   БЛОК 2. Серверный LOGON-триггер для ограничения и аудита подключений TestAdmin
   ============================================================================ */
USE master;
GO

CREATE OR ALTER TRIGGER trg_AuditAndRestrictTestAdminLogon
ON ALL SERVER
WITH EXECUTE AS 'sa' -- Выполняем от имени sa, чтобы TestAdmin не требовались прямые права на таблицу аудита
FOR LOGON
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. Фильтр: триггер проверяет ТОЛЬКО пользователя TestAdmin (остальные логины проходят без задержек)
    IF ORIGINAL_LOGIN() <> N'TestAdmin'
        RETURN;

    DECLARE @Now         DATETIME2(0)  = SYSDATETIME();
    DECLARE @CurrentTime TIME(0)       = CAST(@Now AS TIME(0));
    DECLARE @ServerName  SYSNAME       = @@SERVERNAME;
    DECLARE @HostName    NVARCHAR(128) = ISNULL(HOST_NAME(), N'');
    DECLARE @AppName     NVARCHAR(128) = ISNULL(APP_NAME(), N'');
    DECLARE @ClientIP    VARCHAR(48);
    DECLARE @Reason      NVARCHAR(500) = N'';

    -- Получаем IP-адрес текущего подключающегося сеанса
    SELECT @ClientIP = client_net_address
    FROM sys.dm_exec_connections
    WHERE session_id = @@SPID;

    -- Вычисляем номер дня недели независимо от настройки @@DATEFIRST (1 = Пн, 2 = Вт, 3 = Ср, ..., 7 = Вс)
    DECLARE @IsoDayOfWeek INT = ((DATEPART(WEEKDAY, @Now) + @@DATEFIRST - 2) % 7) + 1;

    -- 2. Проверка имени сервера (DBServerv)
    -- Примечание: если на локальном тестовом стенде имя экземпляра отличается от DBServerv,
    -- эта проверка корректно зафиксирует несоответствие имени сервера и отклонит вход.
    IF @ServerName <> N'DBServerv'
    BEGIN
        SET @Reason += N'Недопустимый сервер: [' + @ServerName + N'] (разрешён только DBServerv). ';
    END

    -- 3. Проверка расписания (Среда, с 15:05 до 16:40)
    IF @IsoDayOfWeek <> 3 OR @CurrentTime NOT BETWEEN CAST('15:05:00' AS TIME(0)) AND CAST('16:40:00' AS TIME(0))
    BEGIN
        SET @Reason += N'Подключение вне времени учебных пар (разрешено только в среду с 15:05 до 16:40). ';
    END

    -- 4. Проверка рабочей станции по шаблону PCXXX-YY (аудитории 002 и 005)
    IF NOT (@HostName LIKE N'PC002-[0-9][0-9]' OR @HostName LIKE N'PC005-[0-9][0-9]')
    BEGIN
        SET @Reason += N'Недопустимый компьютер: [' + @HostName + N'] (разрешены только PC002-YY и PC005-YY). ';
    END

    -- 5. Если выявлено хотя бы одно нарушение — фиксируем попытку в БД и разрываем соединение
    IF LEN(@Reason) > 0
    BEGIN
        -- Проверяем, что БД DBServerv доступна для записи
        IF DB_ID(N'DBServerv') IS NOT NULL AND DATABASEPROPERTYEX(N'DBServerv', 'Status') = 'ONLINE'
        BEGIN
            INSERT INTO DBServerv.dbo.LogAuditTestAdmin (
                AttemptTime,
                LoginName,
                ServerName,
                HostName,
                ClientIP,
                AppName,
                DenialReason
            )
            VALUES (
                @Now,
                ORIGINAL_LOGIN(),
                @ServerName,
                @HostName,
                @ClientIP,
                @AppName,
                @Reason
            );
        END

        -- Фиксируем вставку в журнал аудита до принудительного обрыва сессии
        IF @@TRANCOUNT > 0
            COMMIT TRANSACTION;

        -- Генерируем необработанное исключение, чтобы SQL Server немедленно отклонил вход
        THROW 50001, @Reason, 1;
    END
END
GO

-- Проверка журнала
SELECT * FROM DBServerv.dbo.LogAuditTestAdmin ORDER BY AuditID DESC;