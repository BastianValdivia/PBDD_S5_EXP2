-- =========================================================================
-- EVALUACION SUMATIVA 2 - PRY2206
-- CALCULO DE APORTES A SBIF POR TRANSACCIONES DE AVANCES EN EFECTIVO
-- =========================================================================

-- =========================================================================
-- PARTE 1: CREACION DE USUARIO
-- Ejecutar como SYSTEM conectado a XEPDB1
-- =========================================================================

CREATE USER SUMATIVA_2206_P2 IDENTIFIED BY "PRY2206.sumativa_2"
DEFAULT TABLESPACE "USERS"
TEMPORARY TABLESPACE "TEMP";

ALTER USER SUMATIVA_2206_P2 QUOTA UNLIMITED ON USERS;

GRANT CREATE SESSION TO SUMATIVA_2206_P2;
GRANT "RESOURCE" TO SUMATIVA_2206_P2;

ALTER USER SUMATIVA_2206_P2 DEFAULT ROLE "RESOURCE";









-- =========================================================================
-- PARTE 2: CREACION Y POBLACION DE TABLAS
-- Ejecutar Script_prueba2_B.sql como usuario SUMATIVA_2206_P2
-- =========================================================================








-- =========================================================================
-- PARTE 3: BLOQUE PL/SQL PARA CALCULO DE APORTES SBIF
-- Ejecutar como usuario: SUMATIVA_2206_P2
-- =========================================================================

DECLARE
    -- =====================================================================
    -- SECCION 1: DECLARACION DE VARIABLES
    -- =====================================================================
    
    -- Variable para almacenar el año actual
    -- Tipo NUMBER con 4 digitos para años como 2026
    v_anio_actual NUMBER(4);
    
    -- Variables para almacenar informacion del cliente
    -- %TYPE asegura que el tipo de dato coincida con la columna de la tabla
    v_numrun CLIENTE.numrun%TYPE;                    -- RUT del cliente sin digito verificador
    v_dvrun CLIENTE.dvrun%TYPE;                      -- Digito verificador del RUT
    
    -- Variables para informacion de la transaccion
    v_nro_tarjeta TRANSACCION_TARJETA_CLIENTE.nro_tarjeta%TYPE;           -- Numero de tarjeta
    v_nro_transaccion TRANSACCION_TARJETA_CLIENTE.nro_transaccion%TYPE;   -- Numero de transaccion
    v_fecha_transaccion TRANSACCION_TARJETA_CLIENTE.fecha_transaccion%TYPE; -- Fecha de la transaccion
    v_tipo_transaccion TIPO_TRANSACCION_TARJETA.nombre_tptran_tarjeta%TYPE; -- Tipo: Avance o Super Avance
    v_monto_total TRANSACCION_TARJETA_CLIENTE.monto_total_transaccion%TYPE; -- Monto total incluyendo interes
    
    -- Variables para el calculo del aporte SBIF
    v_porcentaje_aporte TRAMO_APORTE_SBIF.porc_aporte_sbif%TYPE; -- Porcentaje segun tramo (1%, 2%, 3%, 4%, 7%)
    v_aporte_sbif NUMBER(10);                                    -- Aporte calculado en pesos chilenos
    
    -- =====================================================================
    -- SECCION 2: DECLARACION DE CURSORES EXPLICITOS
    -- =====================================================================
    
    -- CURSOR 1: Cursor sin parametros para obtener transacciones
    -- Funcion: Recupera todas las transacciones de avances del año actual
    -- Ordena: Por fecha ascendente y luego por RUT ascendente
    -- IMPORTANTE: Este ORDER BY asegura que los datos se inserten en el orden requerido en DETALLE
    CURSOR cur_transacciones_avances IS
        SELECT c.numrun,                           -- Obtener RUT del cliente
               c.dvrun,                            -- Obtener digito verificador
               t.nro_tarjeta,                      -- Obtener numero de tarjeta
               t.nro_transaccion,                  -- Obtener numero de transaccion
               t.fecha_transaccion,                -- Obtener fecha
               tt.nombre_tptran_tarjeta,           -- Obtener tipo de transaccion
               t.monto_total_transaccion           -- Obtener monto total
        FROM TRANSACCION_TARJETA_CLIENTE t         -- Tabla principal de transacciones
        INNER JOIN TARJETA_CLIENTE tc ON t.nro_tarjeta = tc.nro_tarjeta  -- Unir con tarjetas
        INNER JOIN CLIENTE c ON tc.numrun = c.numrun                     -- Unir con clientes
        INNER JOIN TIPO_TRANSACCION_TARJETA tt ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta -- Unir con tipos
        WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = v_anio_actual     -- Filtrar solo año actual
          AND tt.nombre_tptran_tarjeta LIKE '%Avance en Efectivo'        -- Filtrar solo avances (normal y super)
        ORDER BY t.fecha_transaccion ASC, c.numrun ASC;                  -- Ordenar segun requerimientos
    
    -- CURSOR 2: Cursor con parametro para generar resumen mensual
    CURSOR cur_resumen_mensual(p_mes_anno VARCHAR2) IS
        SELECT CASE 
                   WHEN tipo_transaccion LIKE 'S%per%' THEN 'Super Avance en Efectivo'
                   ELSE 'Avance en Efectivo'
               END AS tipo_limpio,
               SUM(monto_transaccion) AS monto_total,   -- Sumar todos los montos del mes
               SUM(aporte_sbif) AS aporte_total         -- Sumar todos los aportes del mes
        FROM DETALLE_APORTE_SBIF                        -- Tabla que acabamos de llenar
        WHERE TO_CHAR(fecha_transaccion, 'MM') || TO_CHAR(EXTRACT(YEAR FROM fecha_transaccion)) = p_mes_anno
        GROUP BY CASE 
                     WHEN tipo_transaccion LIKE 'S%per%' THEN 'Super Avance en Efectivo'
                     ELSE 'Avance en Efectivo'
                 END
        ORDER BY CASE 
                     WHEN tipo_transaccion LIKE 'S%per%' THEN 'Super Avance en Efectivo'
                     ELSE 'Avance en Efectivo'
                 END ASC;  -- Orden alfabetico: Avance antes que Super
    
    -- =====================================================================
    -- SECCION 3: DECLARACION DE EXCEPCIONES PERSONALIZADAS
    -- =====================================================================
    
    -- Excepcion 1: Se lanza cuando un monto no cae en ningun tramo de la tabla TRAMO_APORTE_SBIF
    exc_porcentaje_no_encontrado EXCEPTION;
    
    -- Excepcion 2: Se lanza cuando se detecta un monto negativo o cero
    exc_monto_invalido EXCEPTION;

BEGIN
    -- =====================================================================
    -- SECCION 4: INICIALIZACION
    -- =====================================================================
    
    -- Obtener el año actual del sistema de forma dinamica
    v_anio_actual := EXTRACT(YEAR FROM SYSDATE);
    
    -- =====================================================================
    -- SECCION 5: LIMPIEZA DE TABLAS
    -- =====================================================================
    
    -- TRUNCATE borra todos los registros de la tabla de forma rapida
    EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_APORTE_SBIF';
    
    -- Limpiar tambien la tabla de resumen
    EXECUTE IMMEDIATE 'TRUNCATE TABLE RESUMEN_APORTE_SBIF';
    
    -- =====================================================================
    -- SECCION 6: PROCESAMIENTO DE TRANSACCIONES (DETALLE)
    -- =====================================================================
    
    -- Abrir el cursor para empezar a leer las transacciones
    OPEN cur_transacciones_avances;
    
    -- LOOP infinito que se rompe con EXIT WHEN
    LOOP
        -- FETCH obtiene la siguiente fila del cursor ya ordenada
        FETCH cur_transacciones_avances INTO v_numrun,
                                             v_dvrun,
                                             v_nro_tarjeta,
                                             v_nro_transaccion,
                                             v_fecha_transaccion,
                                             v_tipo_transaccion,
                                             v_monto_total;
        
        -- EXIT WHEN sale del loop cuando no hay mas filas
        EXIT WHEN cur_transacciones_avances%NOTFOUND;
        
        -- =====================================================================
        -- SECCION 7: VALIDACION DE DATOS
        -- =====================================================================
        
        -- Si el monto es menor o igual a cero, es invalido
        IF v_monto_total <= 0 THEN
            RAISE exc_monto_invalido;
        END IF;
        
        -- =====================================================================
        -- SECCION 8: CALCULO DEL APORTE SBIF
        -- =====================================================================
        
        -- Bloque BEGIN-END anidado para manejar excepciones localmente
        BEGIN
            -- SELECT INTO busca el porcentaje correspondiente al monto
            SELECT porc_aporte_sbif INTO v_porcentaje_aporte
            FROM TRAMO_APORTE_SBIF
            WHERE v_monto_total >= tramo_inf_av_sav      -- Monto mayor o igual al limite inferior
              AND v_monto_total <= tramo_sup_av_sav;     -- Y menor o igual al limite superior
        EXCEPTION
            -- Si no se encuentra ningun tramo que contenga el monto
            WHEN NO_DATA_FOUND THEN
                RAISE exc_porcentaje_no_encontrado;
        END;
        
        -- Calcular el aporte aplicando la formula
        -- Formula: aporte = monto_total x (porcentaje / 100)
        -- ROUND redondea a 0 decimales (entero) segun requerimiento
        -- Ejemplo: 150000 x (2 / 100) = 150000 x 0.02 = 3000
        v_aporte_sbif := ROUND(v_monto_total * (v_porcentaje_aporte / 100), 0);
        
        -- =====================================================================
        -- SECCION 9: INSERTAR EN TABLA DE DETALLE
        -- =====================================================================
        
        -- INSERT agrega una nueva fila a la tabla
        INSERT INTO DETALLE_APORTE_SBIF VALUES (
            v_numrun,
            v_dvrun,
            v_nro_tarjeta,
            v_nro_transaccion,
            v_fecha_transaccion,
            v_tipo_transaccion,
            v_monto_total,
            v_aporte_sbif
        );
    END LOOP;
    
    -- Cerrar el cursor para liberar recursos
    CLOSE cur_transacciones_avances;
    
    -- =====================================================================
    -- SECCION 10: GENERAR RESUMEN USANDO CURSOR CON PARAMETRO
    -- =====================================================================
    
    -- Primero obtener la lista de meses distintos que existen en el detalle
    FOR mes IN (
        SELECT DISTINCT TO_CHAR(fecha_transaccion, 'MM') || TO_CHAR(EXTRACT(YEAR FROM fecha_transaccion)) AS mes_anno
        FROM DETALLE_APORTE_SBIF
        ORDER BY TO_CHAR(fecha_transaccion, 'MM') || TO_CHAR(EXTRACT(YEAR FROM fecha_transaccion)) ASC
    ) LOOP
        -- Para cada mes, usar el cursor con parametro para obtener el resumen
        -- El cursor agrupa por tipo y los ordena alfabeticamente (Avance antes que Super)
        FOR registro IN cur_resumen_mensual(mes.mes_anno) LOOP
            -- Insertar en RESUMEN en el orden correcto
            -- Como procesamos mes por mes en orden, y el cursor ordena por tipo,
            -- el resultado final queda ordenado por: mes ASC, tipo ASC
            INSERT INTO RESUMEN_APORTE_SBIF VALUES (
                mes.mes_anno,
                registro.tipo_limpio,
                registro.monto_total,
                registro.aporte_total
            );
        END LOOP;
    END LOOP;
    
    -- =====================================================================
    -- SECCION 11: CONFIRMAR CAMBIOS
    -- =====================================================================
    
    -- COMMIT hace permanentes todos los INSERT realizados
    COMMIT;

-- =========================================================================
-- SECCION 12: MANEJO DE EXCEPCIONES
-- =========================================================================

EXCEPTION
    -- Cada WHEN maneja un tipo especifico de error
    
    -- Excepcion personalizada: no se encontro porcentaje para un monto
    WHEN exc_porcentaje_no_encontrado THEN
        ROLLBACK; -- ROLLBACK deshace todos los cambios no confirmados
    
    -- Excepcion personalizada: se detecto un monto invalido
    WHEN exc_monto_invalido THEN
        ROLLBACK; -- Revertir cambios
    
    -- Excepcion predefinida: intento de dividir entre cero
    WHEN ZERO_DIVIDE THEN
        ROLLBACK; -- Revertir cambios
    
    -- Excepcion predefinida: no se encontraron datos esperados
    WHEN NO_DATA_FOUND THEN
        ROLLBACK; -- Revertir cambios
    
    -- Excepcion predefinida: se encontraron multiples filas cuando se esperaba una
    WHEN TOO_MANY_ROWS THEN
        ROLLBACK; -- Revertir cambios
    
    -- OTHERS captura cualquier otra excepcion no manejada anteriormente
    WHEN OTHERS THEN
        ROLLBACK; -- Revertir cambios por seguridad

END; -- Fin del bloque PL/SQL
/


-- Para la revision solo ver las tablas TABLA DETALLE_APORTE_SBIF y RESUMEN_APORTE_SBIF