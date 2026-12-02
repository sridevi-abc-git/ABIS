CREATE OR REPLACE FUNCTION ABCREPORTS.LaserficheRetentionStatuses(
    p_parms      IN OUT t_parameters,
    p_status_ind IN OUT VARCHAR2)
RETURN BLOB
IS
/**************************
 NAME:    LaserficheRetentionStatuses
 PURPOSE: CSV of licenses moved to a non-active status in the date range
 
 REVISIONS:
 Ver   Date        Author           Description
 ----  ----------  ---------------  ------------------------------------
 1.0   9/28/2026   SSoundararajan   1. Created this function.
 1.1   12/2/2026   SSoundararajan   1. One row per license (ROW_NUMBER).
                                    2. From status via LAG instead of
                                       end date = start date match.
**************************/
    lblob_csv  BLOB;
    ld_start   DATE;
    ld_end     DATE;
    lv_csv_row VARCHAR2(8096);
BEGIN
    DBMS_LOB.createtemporary(lblob_csv, TRUE, DBMS_LOB.call);
 
    ld_start := TO_DATE(p_parms.get_value('START_DATE'), 'MM/DD/YYYY');
    ld_end   := TO_DATE(p_parms.get_value('END_DATE'),   'MM/DD/YYYY');
 
    p_parms.upd_value('REPORT_DATE', TO_CHAR(SYSDATE, 'MM/DD/YYYY HH:MI PM'));
 
    FOR rec IN (
        WITH hist AS (
            -- Full status history for every job that hit a non-active status in range
            SELECT h.jobid,
                   h.jobstatuschangeid,
                   h.statusname tostatus,
                   h.effectivestartdate,
                   LAG(h.statusname) OVER (PARTITION BY h.jobid
                                           ORDER BY h.effectivestartdate,
                                                    h.jobstatuschangeid) fromstatus
              FROM extension.jobstatuschange_t h
             WHERE h.jobid IN (SELECT c.jobid
                                 FROM extension.jobstatuschange_t c
                                WHERE TRUNC(c.effectivestartdate) BETWEEN ld_start AND ld_end
                                  AND c.statusname IN ('CANCEL','WTHDRN','NREN',
                                                       'AUTREV','VOIDED','DENIED'))
        ),
        jsc AS (
            -- Keep only the non-active changes in range, licenses only
            SELECT hist.jobid,
                   hist.jobstatuschangeid,
                   api.pkg_columnquery.VALUE(hist.jobid, 'LicenseNumber') licensenum,
                   hist.fromstatus,
                   hist.tostatus,
                   hist.effectivestartdate
              FROM hist
             WHERE TRUNC(hist.effectivestartdate) BETWEEN ld_start AND ld_end
               AND hist.tostatus IN ('CANCEL','WTHDRN','NREN',
                                     'AUTREV','VOIDED','DENIED')
               AND api.pkg_columnquery.VALUE(hist.jobid, 'ObjectDefName') = 'j_License'
        ),
        ranked AS (
            -- One row per license: the most recent change
            SELECT jsc.*,
                   ROW_NUMBER() OVER (PARTITION BY jsc.licensenum
                                      ORDER BY jsc.effectivestartdate DESC,
                                               jsc.jobstatuschangeid DESC) rn
              FROM jsc
              JOIN mart.license l
                ON l.jobid = jsc.jobid
        )
        SELECT licensenum
               || ',"' || fromstatus
               || '","' || tostatus
               || '","' || TO_CHAR(effectivestartdate, 'MM/DD/YYYY')
               || '"' info
          FROM ranked
         WHERE rn = 1
         ORDER BY licensenum
    )
    LOOP
        lv_csv_row := REGEXP_REPLACE(rec.info, '[[:cntrl:]]', '')
                      || CHR(13) || CHR(10);
 
        DBMS_LOB.append(lblob_csv, UTL_RAW.cast_to_raw(lv_csv_row));
    END LOOP;
 
    RETURN lblob_csv;
 
EXCEPTION
    WHEN OTHERS THEN
        rqs_utils.LOG(p_log_type        => 'E',
                      p_job_id          => p_parms.get_value('JOB_ID'),
                      p_seq             => p_parms.get_value('SEQ'),
                      p_source          => 'LaserficheRetentionStatuses',
                      p_msg             => SQLERRM,
                      p_additional_data => NULL,
                      p_error_trace     => DBMS_UTILITY.format_error_backtrace);
 
        p_status_ind := 'E';
 
        RETURN UTL_RAW.cast_to_raw('ERROR: ' || SQLERRM || CHR(13) || CHR(10)
                                   || 'TRACE: ' || DBMS_UTILITY.format_error_backtrace);
END;
/
