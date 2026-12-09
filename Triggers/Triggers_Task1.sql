/* Создание тестовой базы данных, схем, таблиц и процедур */
USE master;
GO

-- Пересоздаём тестовую БД, если она уже существует
IF DB_ID(N'TestTriggersDB') IS NOT NULL
BEGIN
    ALTER DATABASE TestTriggersDB SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE TestTriggersDB;
END
GO

CREATE DATABASE TestTriggersDB;
GO

USE TestTriggersDB;
GO

-- Создаём дополнительную схему для проверки фильтрации (права должны выдаваться только на dbo)
CREATE SCHEMA Sales;
GO

-- Создаём тестовую таблицу и наполняем её данными
CREATE TABLE dbo.Products (
    ProductID INT IDENTITY(1,1) PRIMARY KEY,
    ProductName NVARCHAR(100) NOT NULL,
    Price DECIMAL(10, 2) NOT NULL
);
GO

INSERT INTO dbo.Products (ProductName, Price)
VALUES (N'Ноутбук', 75000.00),
       (N'Монитор', 25000.00),
       (N'Клавиатура', 4500.00);
GO

-- Создаём существующие тестовые процедуры в схеме dbo
CREATE PROCEDURE dbo.usp_GetAllProducts
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ProductID, ProductName, Price FROM dbo.Products;
END
GO

CREATE PROCEDURE dbo.usp_AddProduct
    @ProductName NVARCHAR(100),
    @Price DECIMAL(10, 2)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.Products (ProductName, Price) VALUES (@ProductName, @Price);
END
GO

-- Создаём процедуру в другой схеме (на неё права выдаваться НЕ должны)
CREATE PROCEDURE Sales.usp_GetSalesSummary
AS
BEGIN
    SET NOCOUNT ON;
    SELECT COUNT(*) AS TotalItems FROM dbo.Products;
END
GO

/* Создание роли DevUserRole и выдача прав на существующие процедуры dbo */
-- Создаём роль базы данных
CREATE ROLE DevUserRole;
GO

-- Включаем DevUserRole в стандартные роли чтения и записи данных
ALTER ROLE db_datareader ADD MEMBER DevUserRole;
ALTER ROLE db_datawriter ADD MEMBER DevUserRole;
GO

-- Динамический скрипт для выдачи прав EXECUTE на все существующие процедуры схемы dbo
DECLARE @SqlGrant NVARCHAR(MAX) = N'';

SELECT @SqlGrant += N'GRANT EXECUTE ON OBJECT::' 
                 + QUOTENAME(s.name) + N'.' + QUOTENAME(p.name) 
                 + N' TO DevUserRole;' + CHAR(13) + CHAR(10)
FROM sys.procedures AS p
INNER JOIN sys.schemas AS s ON p.schema_id = s.schema_id
WHERE s.name = N'dbo'; -- Фильтр строго по схеме dbo

-- Выполняем сгенерированный пакет инструкций GRANT
IF LEN(@SqlGrant) > 0
BEGIN
    EXEC sp_executesql @SqlGrant;
END
GO

/* DDL-триггер БД для автоматической выдачи прав на новые процедуры dbo */
CREATE OR ALTER TRIGGER trg_AutoGrantExecuteOnDboProc
ON DATABASE
FOR CREATE_PROCEDURE
AS
BEGIN
    SET NOCOUNT ON;

    -- Извлекаем данные о событии из XML-функции EVENTDATA()
    DECLARE @EventData XML = EVENTDATA();
    DECLARE @SchemaName SYSNAME = @EventData.value('(/EVENT_INSTANCE/SchemaName)[1]', 'SYSNAME');
    DECLARE @ObjectName SYSNAME = @EventData.value('(/EVENT_INSTANCE/ObjectName)[1]', 'SYSNAME');

    -- Проверяем, что процедура создана именно в схеме dbo
    IF @SchemaName = N'dbo'
    BEGIN
        DECLARE @GrantCmd NVARCHAR(500);
        SET @GrantCmd = N'GRANT EXECUTE ON OBJECT::' 
                      + QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@ObjectName) 
                      + N' TO DevUserRole;';

        -- Выдаём право на выполнение роли DevUserRole
        EXEC sp_executesql @GrantCmd;
    END
END
GO

/* Серверный DDL-триггер для предотвращения появления потерянных пользователей */
USE master;
GO

CREATE OR ALTER TRIGGER trg_PreventOrphanedUsersOnDropLogin
ON ALL SERVER
FOR DROP_LOGIN
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @EventData XML = EVENTDATA();
    DECLARE @LoginName SYSNAME = @EventData.value('(/EVENT_INSTANCE/ObjectName)[1]', 'SYSNAME');
    
    -- Извлекаем SID напрямую из EVENTDATA(), так как из sys.server_principals логин уже удалён
    DECLARE @LoginSid VARBINARY(85) = @EventData.value('(/EVENT_INSTANCE/SID)[1]', 'VARBINARY(85)');

    IF @LoginSid IS NULL RETURN;

    -- Таблица для сбора БД, в которых обнаружены связанные пользователи
    DECLARE @OrphanedLocations TABLE (
        DatabaseName SYSNAME,
        UserName SYSNAME
    );

    DECLARE @DbName SYSNAME;
    DECLARE @CheckSql NVARCHAR(MAX);

    -- Курсор по всем пользовательским БД в состоянии ONLINE
    DECLARE db_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT name
        FROM sys.databases
        WHERE database_id > 4 
          AND state = 0;

    OPEN db_cursor;
    FETCH NEXT FROM db_cursor INTO @DbName;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @CheckSql = N'
            SELECT @DbNameParam, name
            FROM ' + QUOTENAME(@DbName) + N'.sys.database_principals
            WHERE sid = @SidParam
              AND type IN (''S'', ''U'', ''G'')
              AND principal_id > 4;';

        INSERT INTO @OrphanedLocations (DatabaseName, UserName)
        EXEC sp_executesql 
            @CheckSql, 
            N'@DbNameParam SYSNAME, @SidParam VARBINARY(85)', 
            @DbNameParam = @DbName, 
            @SidParam = @LoginSid;

        FETCH NEXT FROM db_cursor INTO @DbName;
    END

    CLOSE db_cursor;
    DEALLOCATE db_cursor;

    -- Если найден хотя бы один связанный пользователь — откатываем удаление
    IF EXISTS (SELECT 1 FROM @OrphanedLocations)
    BEGIN
        DECLARE @Details NVARCHAR(MAX) = N'';
        SELECT @Details += N'БД: ' + DatabaseName + N' (Пользователь: ' + UserName + N'); '
        FROM @OrphanedLocations;

        RAISERROR(
            N'Удаление логина [%s] запрещено! Это приведёт к появлению потерянных пользователей (Orphaned Users). Обнаружены связи -> %s',
            16, 1, @LoginName, @Details
        );
        ROLLBACK;
    END
END
GO

/* Проверка работы триггеров и прав */
USE TestTriggersDB;
GO

-- 1. Создаём новую процедуру в схеме dbo (должен сработать триггер trg_AutoGrantExecuteOnDboProc)
CREATE PROCEDURE dbo.usp_NewTestProc
AS
BEGIN
    SELECT 1 AS Result;
END
GO

-- Проверяем права роли DevUserRole на процедуры в БД
SELECT 
    dp.name AS RoleName,
    p.permission_name AS Permission,
    SCHEMA_NAME(o.schema_id) AS SchemaName,
    o.name AS ProcedureName
FROM sys.database_permissions AS p
INNER JOIN sys.database_principals AS dp ON p.grantee_principal_id = dp.principal_id
INNER JOIN sys.objects AS o ON p.major_id = o.object_id
WHERE dp.name = N'DevUserRole';
GO

-- Удаляем новую процедуру
DROP PROCEDURE dbo.usp_NewTestProc

-- 2. Тестируем защиту от потерянных пользователей
USE master;
GO
CREATE LOGIN TestOrphanLogin WITH PASSWORD = N'StrongP@ssw0rd123!', CHECK_POLICY = OFF;
GO

-- Привязываем восстановленный логин к оставшемуся в БД пользователю
USE TestTriggersDB;
GO
ALTER USER TestOrphanUser WITH LOGIN = TestOrphanLogin;
GO

-- Попытка удаления логина
USE master;
GO
BEGIN TRY
    DROP LOGIN TestOrphanLogin;
END TRY
BEGIN CATCH
    PRINT N'Ожидаемый перехват ошибки: ' + ERROR_MESSAGE();
END CATCH
GO