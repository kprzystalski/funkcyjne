# syntax=docker/dockerfile:1
# JupyterLab + Apache Spark: Python (PySpark) i Scala (Almond)
FROM python:3.11-slim-bookworm

ARG SPARK_VERSION=3.5.8
ARG SCALA_VERSION=2.12.18
ARG ALMOND_VERSION=0.15.0
ARG ALMOND_SPARK_VERSION=0.14.0-RC8

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Java 17 oraz narzedzia systemowe.
RUN apt-get update && apt-get install -y --no-install-recommends \
        openjdk-17-jdk-headless ca-certificates curl gzip tini procps \
    && ln -s "$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")" /opt/java \
    && rm -rf /var/lib/apt/lists/*

ENV JAVA_HOME=/opt/java \
    PYSPARK_PYTHON=/usr/local/bin/python \
    SPARK_LOCAL_IP=127.0.0.1 \
    PYTHONUNBUFFERED=1 \
    COURSIER_REPOSITORIES=https://repo.maven.apache.org/maven2 \
    COURSIER_CACHE=/opt/coursier-cache

# Spark uruchamiany bezposrednio w JVM kernela Scala wymaga dostepu
# do wybranych modulow Javy 17 (spark-submit ustawia je sam).
ENV JDK_JAVA_OPTIONS="--add-opens=java.base/java.lang=ALL-UNNAMED --add-opens=java.base/java.lang.invoke=ALL-UNNAMED --add-opens=java.base/java.lang.reflect=ALL-UNNAMED --add-opens=java.base/java.io=ALL-UNNAMED --add-opens=java.base/java.net=ALL-UNNAMED --add-opens=java.base/java.nio=ALL-UNNAMED --add-opens=java.base/java.util=ALL-UNNAMED --add-opens=java.base/java.util.concurrent=ALL-UNNAMED --add-opens=java.base/java.util.concurrent.atomic=ALL-UNNAMED --add-opens=java.base/jdk.internal.ref=ALL-UNNAMED --add-opens=java.base/sun.nio.ch=ALL-UNNAMED --add-opens=java.base/sun.nio.cs=ALL-UNNAMED --add-opens=java.base/sun.security.action=ALL-UNNAMED --add-opens=java.base/sun.util.calendar=ALL-UNNAMED --add-opens=java.security.jgss/sun.security.krb5=ALL-UNNAMED"

# Python, notebooki oraz biblioteki do analizy danych.
RUN python -m pip install --no-cache-dir \
        "jupyterlab>=4,<5" ipykernel nbclient \
        "pyspark==${SPARK_VERSION}" "numpy>=1.24,<2" \
        "pandas>=2,<3" "pyarrow>=12,<20" matplotlib seaborn \
    && python -m ipykernel install --sys-prefix \
        --name python3 --display-name "Python 3 (PySpark)"

# Coursier: AMD64 (Intel/AMD) oraz ARM64 (np. Apple Silicon).
RUN case "$(dpkg --print-architecture)" in \
        amd64) arch=x86_64 ;; \
        arm64) arch=aarch64 ;; \
        *) echo "Unsupported CPU architecture"; exit 1 ;; \
    esac \
    && curl -fsSL --retry 3 "https://github.com/coursier/launchers/raw/master/cs-${arch}-pc-linux.gz" \
        | gzip -dc > /usr/local/bin/cs \
    && chmod 755 /usr/local/bin/cs

# Jupyter nie dziala z uprawnieniami root.
RUN useradd --create-home --uid 1000 --shell /bin/bash notebook \
    && mkdir -p /home/notebook/work /opt/coursier-cache \
    && chown -R notebook:notebook /home/notebook /opt/coursier-cache

ENV HOME=/home/notebook
USER notebook
WORKDIR /home/notebook/work

# Kernel Scala. Pobieranie zaleznosci podczas budowania obrazu,
# aby ograniczyc pobieranie przy pierwszym uruchomieniu notebooka.
# Spark z PyPI i artefakty Maven korzystaja z tej samej wersji Spark.
RUN cs launch --use-bootstrap "almond:${ALMOND_VERSION}" --scala "${SCALA_VERSION}" -- \
        --install --id scala --display-name "Scala 2.12 (Spark)" \
    && cs fetch "org.apache.spark:spark-sql_2.12:${SPARK_VERSION}" \
        "org.apache.spark:spark-mllib_2.12:${SPARK_VERSION}" \
        "sh.almond:almond-spark_2.12:${ALMOND_SPARK_VERSION}" >/dev/null \
    && jupyter kernelspec list

# Test PySpark podczas budowania obrazu.
RUN python -c 'from pyspark.sql import SparkSession; s=SparkSession.builder.master("local[2]").appName("BuildTest").config("spark.ui.enabled","false").getOrCreate(); assert s.range(10).count()==10; s.stop()'

# Test Scala: uruchomienie prawdziwego kernela Jupyter i zadania Spark.
RUN python -c 'import os; from nbformat.v4 import new_notebook, new_code_cell; from nbclient import NotebookClient; n=new_notebook(cells=[new_code_cell("import $ivy.`org.apache.spark::spark-sql:" + os.environ["SPARK_VERSION"] + "`"),new_code_cell("import org.apache.spark.sql._\nval spark = NotebookSparkSession.builder().master(\"local[2]\").appName(\"BuildTest\").config(\"spark.ui.enabled\",\"false\").getOrCreate()"),new_code_cell("assert(spark.range(10).count() == 10L)\nspark.stop()")]); NotebookClient(n, kernel_name="scala", timeout=600).execute(); print("Scala Spark OK")'

EXPOSE 8888 4040 4041
ENTRYPOINT ["/usr/bin/tini", "--"]
# Domyslna autoryzacja tokenem; token jest widoczny w logach.
CMD ["jupyter", "lab", "--ip=0.0.0.0", "--port=8888", "--no-browser", "--ServerApp.root_dir=/home/notebook/work"]
