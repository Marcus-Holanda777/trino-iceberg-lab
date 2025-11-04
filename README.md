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
docker-lakehouse/
│
├── docker-compose.yml
│
├── hive-config/
│   └── hive-site.xml
│
├── hive-metastore-docker/
│   └── Dockerfile
│
└── trino-config/
    ├── config.properties
    ├── jvm.config
    ├── log.properties
    └── catalog/
        ├── iceberg.properties
        └── minio.properties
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
    image: trinodb/trino:435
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

### 2. `hive-metastore-docker/Dockerfile`

Este Dockerfile cria uma imagem customizada do Hive Metastore, adicionando todos os drivers (JARs) necessários que vêm faltando na imagem oficial (S3, Postgres e dependências do AWS SDK).

```dockerfile
# 1. Partimos da imagem 4.1.0
FROM apache/hive-metastore:4.1.0

# 2. Trocamos para o usuário ROOT para ter permissão de escrita
USER root

# 3. Definimos as versões de TODOS os JARs
ENV HADOOP_VERSION=3.3.6
ENV AWS_JAVA_SDK_VERSION=1.12.367
ENV POSTGRES_JDBC_VERSION=42.7.3
ENV AWS_SDK_V2_VERSION=2.17.292 

# 4. Baixamos todos os JARs que faltam
RUN curl -L -o /opt/hive/lib/hadoop-aws-${HADOOP_VERSION}.jar \
    [https://repo1.maven.org/maven2/org/apache/hadoop/hadoop-aws/$](https://repo1.maven.org/maven2/org/apache/hadoop/hadoop-aws/$){HADOOP_VERSION}/hadoop-aws-${HADOOP_VERSION}.jar && \
    \
    # AWS SDK v1 (Necessário pelo hadoop-aws)
    curl -L -o /opt/hive/lib/aws-java-sdk-bundle-${AWS_JAVA_SDK_VERSION}.jar \
    [https://repo1.maven.org/maven2/com/amazonaws/aws-java-sdk-bundle/$](https://repo1.maven.org/maven2/com/amazonaws/aws-java-sdk-bundle/$){AWS_JAVA_SDK_VERSION}/aws-java-sdk-bundle-${AWS_JAVA_SDK_VERSION}.jar && \
    \
    # Driver do Postgres
    curl -L -o /opt/hive/lib/postgresql-${POSTGRES_JDBC_VERSION}.jar \
    [https://repo1.maven.org/maven2/org/postgresql/postgresql/$](https://repo1.maven.org/maven2/org/postgresql/postgresql/$){POSTGRES_JDBC_VERSION}/postgresql-${POSTGRES_JDBC_VERSION}.jar && \
    \
    # --- INÍCIO DAS DEPENDÊNCIAS DO AWS SDK v2 ---
    # (Necessárias pelo hadoop-aws-3.3.6 para autorização)
    #
    # Core
    curl -L -o /opt/hive/lib/awscore-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/awscore/$](https://repo1.maven.org/maven2/software/amazon/awssdk/awscore/$){AWS_SDK_V2_VERSION}/awscore-${AWS_SDK_V2_VERSION}.jar && \
    \
    curl -L -o /opt/hive/lib/sdk-core-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/sdk-core/$](https://repo1.maven.org/maven2/software/amazon/awssdk/sdk-core/$){AWS_SDK_V2_VERSION}/sdk-core-${AWS_SDK_V2_VERSION}.jar && \
    \
    # Serviços
    curl -L -o /opt/hive/lib/s3-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/s3/$](https://repo1.maven.org/maven2/software/amazon/awssdk/s3/$){AWS_SDK_V2_VERSION}/s3-${AWS_SDK_V2_VERSION}.jar && \
    \
    curl -L -o /opt/hive/lib/sts-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/sts/$](https://repo1.maven.org/maven2/software/amazon/awssdk/sts/$){AWS_SDK_V2_VERSION}/sts-${AWS_SDK_V2_VERSION}.jar && \
    \
    # Dependências transitivas
    curl -L -o /opt/hive/lib/utils-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/utils/$](https://repo1.maven.org/maven2/software/amazon/awssdk/utils/$){AWS_SDK_V2_VERSION}/utils-${AWS_SDK_V2_VERSION}.jar && \
    \
    curl -L -o /opt/hive/lib/http-client-spi-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/http-client-spi/$](https://repo1.maven.org/maven2/software/amazon/awssdk/http-client-spi/$){AWS_SDK_V2_VERSION}/http-client-spi-${AWS_SDK_V2_VERSION}.jar && \
    \
    curl -L -o /opt/hive/lib/third-party-deps-${AWS_SDK_V2_VERSION}.jar \
    [https://repo1.maven.org/maven2/software/amazon/awssdk/third-party-deps/$](https://repo1.maven.org/maven2/software/amazon/awssdk/third-party-deps/$){AWS_SDK_V2_VERSION}/third-party-deps-${AWS_SDK_V2_VERSION}.jar
    # --- FIM DAS DEPENDÊNCIAS DO AWS SDK v2 ---

# 5. Retornamos ao usuário padrão
USER hive
```

### 3. `hive-config/hive-site.xml`

Configuração principal do Hive Metastore.

```xml
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<configuration>

  <property>
    <name>javax.jdo.option.ConnectionDriverName</name>
    <value>org.postgresql.Driver</value>
  </property>
  <property>
    <name>javax.jdo.option.ConnectionURL</name>
    <value>jdbc:postgresql://postgres-metastore-db:5432/metastore</value>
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
    <name>hive.metastore.warehouse.dir</name>
    <value>s3a://data-lake/warehouse</value>
  </property>

  <property>
    <name>fs.s3a.endpoint</name>
    <value>http://minio:9000</value>
  </property>
  <property>
    <name>fs.s3a.access.key</name>
    <value>minioadmin</value>
  </property>
  <property>
    <name>fs.s3a.secret.key</name>
    <value>minioadmin</value>
  </property>
  <property>
    <name>fs.s3a.path.style.access</name>
    <value>true</value>
  </property>
  <property>
    <name>fs.s3a.impl</name>
    <value>org.apache.hadoop.fs.s3a.S3AFileSystem</value>
  </property>

  <property>
    <name>hive.metastore.schema.verification</name>
    <value>false</value>
  </property>
  <property>
    <name>datanucleus.schema.autoCreateTables</name>
    <value>true</value>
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

### 4. `trino-config/config.properties`

```properties
coordinator=true
node-scheduler.include-coordinator=true
http-server.http.port=8080
query.max-memory=1GB
query.max-memory-per-node=1GB
discovery-server.enabled=true
discovery.uri=http://trino-coordinator:8080
```

### 5. `trino-config/jvm.config`

```
-server
-Xmx2G
-XX:+UseG1GC
-XX:G1HeapRegionSize=16M
-XX:+UseLargePages
-XX:+ExitOnOutOfMemoryError
-Djava.security.krb5.conf=/dev/null
```

### 6. `trino-config/log.properties`

```properties
io.trino=INFO
```

### 7. `trino-config/catalog/iceberg.properties`

Este arquivo configura o conector Iceberg.

```properties
connector.name=iceberg
iceberg.catalog.type=hive
hive.metastore.uri=thrift://hive-metastore:9083

# Configurações do S3 (MinIO)
hive.s3.endpoint=http://minio:9000
hive.s3.aws-access-key=minioadmin
hive.s3.aws-secret-key=minioadmin
hive.s3.path-style-access=true
```

### 8. `trino-config/catalog/minio.properties`

(Bônus) Conector Hive para ler dados "não-Iceberg" (ex: CSVs, Parquets soltos).

```properties
connector.name=hive
hive.metastore.uri=thrift://hive-metastore:9083

# Configurações do S3 (MinIO)
hive.s3.endpoint=http://minio:9000
hive.s3.aws-access-key=minioadmin
hive.s3.aws-secret-key=minioadmin
hive.s3.path-style-access=true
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
    docker compose logs -f trino-coordinator
    ```

## 💻 Acessando os Serviços

* **Trino Web UI:** `http://localhost:8080`
* **MinIO Web UI:** `http://localhost:9001`
    * **Usuário:** `minioadmin`
    * **Senha:** `minioadmin`

## ✅ Testando o Ambiente

Vamos conectar ao Trino e criar nossa primeira tabela Iceberg.

1.  Abra um shell dentro do contêiner do Trino:

    ```bash
    docker exec -it trino-coordinator trino
    ```

2.  Você verá o prompt `trino>`. Agora, execute os seguintes comandos SQL:

3.  **Criar um Schema (Banco de Dados):**
    *Nota: O `location` é crucial. Ele diz ao Trino para usar nosso bucket MinIO.*

    ```sql
    CREATE SCHEMA iceberg.default
    WITH (location = 's3a://data-lake/warehouse/default');
    ```

4.  **Criar uma Tabela:**

    ```sql
    CREATE TABLE iceberg.default.usuarios (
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
    INSERT INTO iceberg.default.usuarios VALUES
    (1, 'Alice', DATE '2023-01-01'),
    (2, 'Bob', DATE '2023-01-02');
    ```

6.  **Consultar os Dados:**

    ```sql
    SELECT * FROM iceberg.default.usuarios;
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
    Vá até a UI do MinIO (`http://localhost:9001`) e navegue para `data-lake/warehouse/default/usuarios`. Você verá:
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