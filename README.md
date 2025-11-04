# Data Lakehouse Local com Docker: Trino, Iceberg, MinIO e Hive

Este projeto cria um ambiente de *data lakehouse* moderno e 100% local, utilizando Docker Compose. É o *stack* perfeito para aprender e testar conceitos de engenharia de dados, como tabelas transacionais (ACID) em um *data lake*, consultas federadas e gerenciamento de metadados.

## 🚀 Componentes da Stack

* **[Trino](https://trino.io/):** O motor de consulta SQL distribuído. É o "cérebro" do nosso *lakehouse*, usado para ler e escrever dados.
* **[Apache Iceberg](https://iceberg.apache.org/):** O formato de tabela aberta que adiciona superpoderes ao seu *data lake*, como transações ACID, *time travel* e evolução de esquema.
* **[MinIO](https://min.io/):** Um armazenamento de objetos de alto desempenho compatível com o S3. Ele atua como nosso *data lake*, armazenando os arquivos de dados (Parquet) e metadados (JSON, Avro) do Iceberg.
* **[Apache Hive Metastore](https://cwiki.apache.org/confluence/display/hive/design#Design-Metastore):** O catálogo central. Ele armazena os metadados das tabelas (ex: "onde estão os arquivos da tabela X?"), permitindo que o Trino as encontre.
* **[PostgreSQL](https://www.postgresql.org/):** Um banco de dados relacional robusto, usado aqui como o banco de dados *backend* para o próprio Hive Metastore.

## 🗺️ Arquitetura

O fluxo de uma consulta funciona assim:

1.  O **Usuário** envia uma query SQL (ex: `SELECT * FROM ...`) para o **Trino**.
2.  O **Trino** pergunta ao **Hive Metastore**: "Onde estão os metadados desta tabela?"
3.  O **Hive Metastore** consulta seu banco de dados **PostgreSQL** para encontrar a localização do arquivo de metadados mais recente do Iceberg.
4.  O Metastore retorna a localização (ex: `s3a://data-lake/tabela/metadata/v5.json`) para o Trino.
5.  O **Trino** lê esse arquivo de metadados no **MinIO** para descobrir quais arquivos de dados Parquet ele precisa ler.
6.  O Trino lê os arquivos de dados Parquet diretamente do **MinIO** e retorna os resultados para o usuário.

```
[ Usuário (CLI/UI) ] -> [ Trino (Porta 8080) ]
                              |
                              +--> [ Hive Metastore (Porta 9083) ] --> [ PostgreSQL (DB do Metastore) ]
                              |
                              +--> [ MinIO (Porta 9000/9001) ] (Armazena arquivos .parquet/.json)
```

##  prerequisites Pré-requisitos

* [Docker](https://www.docker.com/products/docker-desktop/)
* [Docker Compose](https://docs.docker.com/compose/install/) (geralmente já vem com o Docker Desktop)

## 📂 Estrutura de Arquivos

Para executar este projeto, sua estrutura de pastas deve ser exatamente esta:

```
trino-iceberg-lab/
│
├── docker-compose.yml
├── Dockerfile
│
└── config/
    ├── hive/
    │   └── hive-site.xml
    └── trino/
        ├── catalog/
        │   ├── hive.properties
        │   └── iceberg.properties
        ├── config.properties
        └── jvm.config
```

---

## 🛠️ Arquivos de Configuração

Aqui está o conteúdo de cada arquivo necessário.

### 1. `docker-compose.yml`

Este é o arquivo principal que orquestra todos os serviços.

```yaml
networks:
  trino-network:
    driver: bridge

volumes:
  postgres-data:
  minio-data:

services:
  # 1. Banco de dados do Metastore
  postgres-db:
    image: postgres:14
    container_name: postgres-db
    hostname: postgres-db
    volumes:
      - postgres-data:/var/lib/postgresql/data
    environment:
      - POSTGRES_DB=metastore
      - POSTGRES_USER=hive
      - POSTGRES_PASSWORD=hive
    ports:
      - "5432:5432" # Opcional: para debug
    networks:
      - trino-network

  # 2. Storage de Objetos (S3)
  minio:
    image: minio/minio:RELEASE.2025-09-07T16-13-09Z
    container_name: minio
    volumes:
      - minio-data:/data
    environment:
      - MINIO_ROOT_USER=minio
      - MINIO_ROOT_PASSWORD=minio123
    command: server /data --console-address ":9001"
    ports:
      - "9000:9000" # API S3
      - "9001:9001" # Console Web
    networks:
      - trino-network

  # 3. Setup do Bucket no MinIO
  minio-setup:
    image: minio/mc:latest
    container_name: minio-setup
    depends_on:
      - minio
    entrypoint: >
      /bin/sh -c "
      sleep 10;
      until (/usr/bin/mc alias set local http://minio:9000 minio minio123) do echo '...waiting...' && sleep 1; done;
      /usr/bin/mc rm -r --force local/iceberg;
      /usr/bin/mc rm -r --force local/hive;
      /usr/bin/mc mb local/iceberg;
      /usr/bin/mc mb local/hive; 
      /usr/bin/mc anonymous set public local/iceberg;
      /usr/bin/mc anonymous set public local/hive;
      exit 0;
      "
    networks:
      - trino-network

  # 4. O Catálogo (Hive Metastore)
  hive-metastore:
    build: .
    container_name: hive-metastore
    depends_on:
      - postgres-db
      - minio-setup
    volumes:
      # Injeta o hive-site.xml que criamos
      - ./config/hive/hive-site.xml:/opt/hive/conf/hive-site.xml
    environment:
      SERVICE_NAME: metastore
      DB_DRIVER: postgres
    ports:
      - "9083:9083" # Porta Thrift para o Trino conectar
    networks:
      - trino-network

  # 5. O Motor de Consulta (Trino)
  trino:
    image: trinodb/trino:477
    container_name: trino
    depends_on:
      - hive-metastore
    volumes:
      # Injeta toda a pasta de config do Trino
      - ./config/trino:/etc/trino

    ports:
      - "8080:8080" # UI e API do Trino
    networks:
      - trino-network
```

### 2. `Dockerfile`

Este Dockerfile cria uma imagem customizada do Hive Metastore, adicionando todos os drivers (JARs) necessários que vêm faltando na imagem oficial (S3, Postgres e dependências do AWS SDK).

```dockerfile
# 1. Partimos da imagem 4.1.0
FROM apache/hive:4.0.0

# 2. Definimos as versões dos JARs compatíveis
ENV HADOOP_VERSION=3.3.6
ENV AWS_JAVA_SDK_VERSION=1.12.367
ENV POSTGRES_JDBC_VERSION=42.7.3

USER root

RUN apt-get update && apt-get install -y curl

# 3. Baixamos os JARs que faltam e os colocamos na pasta /opt/hive/lib/
RUN curl -L -o /opt/hive/lib/hadoop-aws-${HADOOP_VERSION}.jar \
    https://repo1.maven.org/maven2/org/apache/hadoop/hadoop-aws/${HADOOP_VERSION}/hadoop-aws-${HADOOP_VERSION}.jar && \
    \
    curl -L -o /opt/hive/lib/aws-java-sdk-bundle-${AWS_JAVA_SDK_VERSION}.jar \
    https://repo1.maven.org/maven2/com/amazonaws/aws-java-sdk-bundle/${AWS_JAVA_SDK_VERSION}/aws-java-sdk-bundle-${AWS_JAVA_SDK_VERSION}.jar && \
    \
    curl -L -o /opt/hive/lib/postgresql-${POSTGRES_JDBC_VERSION}.jar \
    https://repo1.maven.org/maven2/org/postgresql/postgresql/${POSTGRES_JDBC_VERSION}/postgresql-${POSTGRES_JDBC_VERSION}.jar
  
USER hive
```

### 3. `config/hive/hive-site.xml`

Configuração principal do Hive Metastore.

```xml
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<configuration>
    <property>
        <name>javax.jdo.option.ConnectionURL</name>
        <value>jdbc:postgresql://postgres-db:5432/metastore</value>
    </property>
    <property>
        <name>javax.jdo.option.ConnectionDriverName</name>
        <value>org.postgresql.Driver</value>
    </property>
    <property>
        <name>javax.jdo.option.ConnectionUserName</name>
        <value>hive</value>
    </property>
    <property>
        <name>javax.jdo.option.ConnectionPassword</name>
        <value>hive</value>
    </property>

    <property>
        <name>datanucleus.autoCreateSchema</name>
        <value>false</value>
    </property>
    <property>
        <name>hive.metastore.schema.verification</name>
        <value>true</value>
    </property>
    <property>
        <name>hive.metastore.schema.verification.record.version</name>
        <value>true</value>
    </property>

    <property>
        <name>hive.metastore.warehouse.dir</name>
        <value>s3a://hive/warehouse</value>
    </property>

    <property>
        <name>fs.defaultFS</name>
        <value>s3a://minio:9000</value>
    </property>
    <property>
        <name>fs.s3a.connection.ssl.enabled</name>
        <value>false</value>
    </property>
    <property>
        <name>fs.s3a.impl</name>
        <value>org.apache.hadoop.fs.s3a.S3AFileSystem</value>
    </property>
    <property>
        <name>fs.s3a.endpoint</name>
        <value>http://minio:9000</value>
    </property>
    <property>
        <name>fs.s3a.access.key</name>
        <value>minio</value>
    </property>
    <property>
        <name>fs.s3a.secret.key</name>
        <value>minio123</value>
    </property>
    <property>
        <name>fs.s3a.path.style.access</name>
        <value>true</value>
    </property>

    <property>
        <name>metastore.thrift.uris</name>
        <value>thrift://hive-metastore:9083</value>
    </property>
     <property>
        <name>metastore.task.threads.always</name>
        <value>org.apache.hadoop.hive.metastore.events.EventCleanerTask,org.apache.hadoop.hive.metastore.MaterializationsCacheCleanerTask</value>
    </property>
    <property>
        <name>metastore.expression.proxy</name>
        <value>org.apache.hadoop.hive.metastore.DefaultPartitionExpressionProxy</value>
    </property>
    <property>
        <name>hive.metastore.pre.event.listeners</name>
        <value>org.apache.hadoop.hive.ql.security.authorization.AuthorizationPreEventListener</value>
    </property>
    <property>
        <name>hive.security.metastore.authorization.manager</name>
        <value>org.apache.hadoop.hive.ql.security.authorization.StorageBasedAuthorizationProvider</value>
    </property>
</configuration>
```

### 4. `config/trino/config.properties`

```properties
coordinator=true
node-scheduler.include-coordinator=true
http-server.http.port=8080
discovery.uri=http://localhost:8080
query.max-memory=6GB
query.max-memory-per-node=6GB
node.environment=development
```

### 5. `config/trino/jvm.config`

```
-server
-Xmx11G
-XX:InitialRAMPercentage=80
-XX:MaxRAMPercentage=80
-XX:G1HeapRegionSize=32M
-XX:+ExplicitGCInvokesConcurrent
-XX:+ExitOnOutOfMemoryError
-XX:+HeapDumpOnOutOfMemoryError
-XX:-OmitStackTraceInFastThrow
-XX:ReservedCodeCacheSize=512M
-XX:PerMethodRecompilationCutoff=10000
-XX:PerBytecodeRecompilationCutoff=10000
-Djdk.attach.allowAttachSelf=true
-Djdk.nio.maxCachedBufferSize=2000000
-Dfile.encoding=UTF-8
-XX:+EnableDynamicAgentLoading
```

### 6. `config/trino/catalog/iceberg.properties`

Este arquivo configura o conector Iceberg.

```properties
connector.name=iceberg
iceberg.catalog.type=hive_metastore
iceberg.file-format=PARQUET
iceberg.compression-codec=ZSTD
iceberg.unique-table-location=false
iceberg.register-table-procedure.enabled=true
hive.metastore.uri=thrift://hive-metastore:9083
fs.native-s3.enabled=true
s3.endpoint=http://minio:9000
s3.aws-access-key=minio
s3.aws-secret-key=minio123
s3.path-style-access=true
s3.region=us-east-1
```

### 7. `config/trino/catalog/hive.properties`

(Bônus) Conector Hive para ler dados "não-Iceberg" (ex: CSVs, Parquets soltos).

```properties
connector.name=hive
hive.metastore.uri=thrift://hive-metastore:9083
hive.storage-format=PARQUET
hive.compression-codec=ZSTD
hive.metastore.thrift.delete-files-on-drop=true
hive.non-managed-table-writes-enabled=true
fs.native-s3.enabled=true
s3.path-style-access=true
s3.endpoint=http://minio:9000
s3.aws-access-key=minio
s3.aws-secret-key=minio123
s3.region=us-east-1
```

---

## ▶️ Como Executar

Com todos os arquivos acima criados na estrutura correta:

1.  Abra um terminal na pasta raiz do projeto (`docker-lakehouse/`).
2.  Execute o comando para construir a imagem customizada do Hive e iniciar todos os serviços:

    ```bash
    docker compose up -d --build
    ```
    (A flag `--build` é essencial na primeira vez para construir a imagem do `hive-metastore`).

3.  Aguarde cerca de 1-2 minutos para todos os serviços iniciarem e se estabilizarem.
4.  Você pode verificar os logs para garantir que tudo está saudável:

    ```bash
    # Ver logs de todos os serviços
    docker compose logs -f
    
    # Ver logs específicos do metastore
    docker compose logs -f hive-metastore
    
    # Ver logs específicos do trino
    docker compose logs -f trino
    ```

## 💻 Acessando os Serviços

* **Trino Web UI:** `http://localhost:8080`
* **MinIO Web UI:** `http://localhost:9001`
    * **Usuário:** `minio`
    * **Senha:** `minio123`

## ✅ Testando o Ambiente

Vamos conectar ao Trino e criar nossa primeira tabela Iceberg.

1.  Abra um shell dentro do contêiner do Trino:

    ```bash
    docker exec -it trino trino
    ```

2.  Você verá o prompt `trino>`. Agora, execute os seguintes comandos SQL:

3.  **Criar um Schema (Banco de Dados):**
    *Nota: O `location` é crucial. Ele diz ao Trino para usar nosso bucket MinIO.*

    ```sql
    CREATE SCHEMA iceberg.teste
    WITH (location = 's3a://iceberg/teste/');
    ```

4.  **Criar uma Tabela:**

    ```sql
    CREATE TABLE iceberg.teste.usuarios (
        id INT,
        nome VARCHAR,
        data_cadastro DATE
    )
    WITH (
        format = 'PARQUET',
        partitioning = ARRAY['data_cadastro']
    );
    ```

5.  **Inserir Dados (Transação 1):**

    ```sql
    INSERT INTO iceberg.teste.usuarios VALUES
    (1, 'Alice', DATE '2023-01-01'),
    (2, 'Bob', DATE '2023-01-02');
    ```

6.  **Consultar os Dados:**

    ```sql
    SELECT * FROM iceberg.teste.usuarios;
    ```
    *Resultado:*
    ```
     id | nome  | data_cadastro
    ----+-------+---------------
      1 | Alice | 2023-01-01
      2 | Bob   | 2023-01-02
    (2 rows)
    ```

7.  **Verificar os Arquivos no MinIO:**
    Vá até a UI do MinIO (`http://localhost:9001`) e navegue para `iceberg/teste/usuarios`. Você verá:
    * `data/`: Contém os arquivos Parquet com os dados reais.
    * `metadata/`: Contém os manifestos e snapshots do Iceberg (a "mágica"!).

## ⏹️ Parando o Ambiente

* Para parar os serviços sem apagar os dados:
    ```bash
    docker compose down
    ```

* Para parar os serviços E **apagar todos os dados** (incluindo o banco do Metastore e os dados do MinIO, para um reset completo):
    ```bash
    docker compose down -v
    ```