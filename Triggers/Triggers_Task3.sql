/* Включение CLR и настройки безопасности на уровне сервера и БД */
USE master;
GO

EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
GO

EXEC sp_configure 'clr enabled', 1;
RECONFIGURE;
GO

-- Для SQL Server 2017 и новее: отключаем clr strict security для работы через TRUSTWORTHY ON
IF EXISTS (SELECT 1 FROM sys.configurations WHERE name = N'clr strict security')
BEGIN
    EXEC sp_configure 'clr strict security', 0;
    RECONFIGURE;
END
GO

-- Включаем TRUSTWORTHY для целевой БД (необходимо для EXTERNAL_ACCESS)
ALTER DATABASE TestTriggersDB SET TRUSTWORTHY ON;
GO

/* Загрузка DLL и создание CLR DDL-триггера */
USE TestTriggersDB;
GO

IF EXISTS (SELECT 1 FROM sys.triggers WHERE name = N'trg_ClrAuditProceduresAndFunctions')
    DROP TRIGGER trg_ClrAuditProceduresAndFunctions ON DATABASE;
GO

IF EXISTS (SELECT 1 FROM sys.assemblies WHERE name = N'DdlAuditClrAssembly')
    DROP ASSEMBLY DdlAuditClrAssembly;
GO

-- Регистрация сборки из DLL
CREATE ASSEMBLY DdlAuditClrAssembly
FROM N'C:\Users\rusla\source\repos\staretc\Pawnshop_DB\Triggers\TriggersDdlAuditClrTrigger.dll'
WITH PERMISSION_SET = EXTERNAL_ACCESS;
GO

-- Создание триггера на создание, изменение и удаление процедур и функций
CREATE TRIGGER trg_ClrAuditProceduresAndFunctions
ON DATABASE
FOR 
    CREATE_PROCEDURE, ALTER_PROCEDURE, DROP_PROCEDURE,
    CREATE_FUNCTION, ALTER_FUNCTION, DROP_FUNCTION
AS
EXTERNAL NAME DdlAuditClrAssembly.DdlAuditTriggers.AuditDdlChanges;
GO

/* ТЕСТЫ */

USE TestTriggersDB;
GO

CREATE FUNCTION dbo.fn_TestAudit (@Val INT)
RETURNS INT
AS
BEGIN
    RETURN @Val * 2;
END
GO

ALTER FUNCTION dbo.fn_TestAudit (@Val INT)
RETURNS INT
AS
BEGIN
    RETURN @Val * 10;
END
GO

DROP FUNCTION dbo.fn_TestAudit;
GO