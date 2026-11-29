USE GlobalFreelancersDB;
GO
SELECT TOP (10) * FROM etl.LoadBatch ORDER BY batch_id DESC;
SELECT (SELECT COUNT(*) FROM staging.FreelancersRaw) AS staging_rows_all_batches,
       (SELECT COUNT(*) FROM processed.Freelancer) AS processed_rows,
       (SELECT COUNT(*) FROM processed.Country) AS countries,
       (SELECT COUNT(*) FROM processed.[Language]) AS languages,
       (SELECT COUNT(*) FROM processed.Skill) AS skills;
SELECT column_name, issue_type, COUNT(*) AS issue_count
FROM etl.DataQualityIssue
WHERE batch_id=(SELECT MAX(batch_id) FROM etl.LoadBatch WHERE status='COMPLETED')
GROUP BY column_name, issue_type ORDER BY issue_count DESC, column_name;
SELECT TOP (20) f.freelancer_id, f.full_name, f.gender, f.age,
       c.country_name, l.language_name, s.skill_name,
       f.years_of_experience, f.hourly_rate_usd, f.rating,
       f.is_active, f.client_satisfaction_pct
FROM processed.Freelancer f
JOIN processed.Country c ON f.country_id=c.country_id
JOIN processed.[Language] l ON f.language_id=l.language_id
JOIN processed.Skill s ON f.primary_skill_id=s.skill_id
ORDER BY f.freelancer_id;
SELECT c.country_name, COUNT(*) AS freelancer_count,
       CAST(AVG(f.hourly_rate_usd) AS DECIMAL(10,2)) AS avg_hourly_rate_usd
FROM processed.Freelancer f
JOIN processed.Country c ON f.country_id=c.country_id
GROUP BY c.country_name ORDER BY freelancer_count DESC;
SELECT COUNT(*) AS invalid_rating_count FROM processed.Freelancer WHERE rating NOT BETWEEN 0 AND 5;
SELECT COUNT(*) AS orphan_country_count FROM processed.Freelancer f
LEFT JOIN processed.Country c ON f.country_id=c.country_id WHERE c.country_id IS NULL;
SELECT COUNT(*) AS duplicate_freelancer_id_count FROM (
    SELECT freelancer_id FROM processed.Freelancer GROUP BY freelancer_id HAVING COUNT(*)>1
) q;
GO
