using System;
using System.Data.SqlTypes;
using System.IO;
using System.Text;
using System.Xml;
using Microsoft.SqlServer.Server;

public class DdlAuditTriggers
{
    private const string LogFilePath = @"C:\CLR_Task_logs\audit.log";

    [SqlTrigger(
        Name = "trg_ClrAuditProceduresAndFunctions",
        Target = "DATABASE",
        Event = "FOR CREATE_PROCEDURE, ALTER_PROCEDURE, DROP_PROCEDURE, CREATE_FUNCTION, ALTER_FUNCTION, DROP_FUNCTION"
    )]
    public static void AuditDdlChanges()
    {
        SqlTriggerContext triggerContext = SqlContext.TriggerContext;

        if (triggerContext == null || triggerContext.EventData == null)
        {
            return;
        }

        try
        {
            XmlDocument xmlDoc = new XmlDocument();
            xmlDoc.LoadXml(triggerContext.EventData.Value);

            string postTime = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/PostTime");
            string loginName = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/LoginName");
            string userName = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/UserName");
            string eventType = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/EventType");
            string objectType = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/ObjectType");
            string schemaName = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/SchemaName");
            string objectName = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/ObjectName");
            string commandText = GetXmlNodeValue(xmlDoc, "/EVENT_INSTANCE/TSQLCommand/CommandText");

            DateTime parsedDate;
            if (DateTime.TryParse(postTime, out parsedDate))
            {
                postTime = parsedDate.ToString("yyyy-MM-dd HH:mm:ss.fff");
            }

            StringBuilder logEntry = new StringBuilder();
            logEntry.AppendLine("======================================================================");
            logEntry.AppendLine(string.Format("Дата:         {0}", postTime));
            logEntry.AppendLine(string.Format("Кто изменил:  Login: {0} | DB User: {1}", loginName, userName));
            logEntry.AppendLine(string.Format("Что изменил:  [{0}] {1}: {2}.{3}", eventType, objectType, schemaName, objectName));
            logEntry.AppendLine("Текст команды:");
            logEntry.AppendLine(commandText.Trim());
            logEntry.AppendLine("======================================================================");
            logEntry.AppendLine();

            string directory = Path.GetDirectoryName(LogFilePath);
            if (!string.IsNullOrEmpty(directory) && !Directory.Exists(directory))
            {
                Directory.CreateDirectory(directory);
            }

            WriteLogWithRetry(LogFilePath, logEntry.ToString());
        }
        catch (Exception ex)
        {
            string errorMessage = string.Format("Ошибка записи DDL-аудита в файл {0}: {1}", LogFilePath, ex.Message);
            throw new InvalidOperationException(errorMessage, ex);
        }
    }

    /// <summary>
    /// Запись в файл с эксклюзивной блокировкой на уровне ОС (без использования Monitor/lock)
    /// </summary>
    private static void WriteLogWithRetry(string path, string content)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(content);
        const int maxAttempts = 20;

        for (int attempt = 1; attempt <= maxAttempts; attempt++)
        {
            try
            {
                using (FileStream fs = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.None))
                {
                    fs.Write(bytes, 0, bytes.Length);
                    fs.Flush();
                }
                return;
            }
            catch (IOException)
            {
                if (attempt == maxAttempts)
                {
                    throw;
                }
            }
        }
    }

    private static string GetXmlNodeValue(XmlDocument doc, string xpath)
    {
        XmlNode node = doc.SelectSingleNode(xpath);
        return node != null ? node.InnerText : "N/A";
    }
}