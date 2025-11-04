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