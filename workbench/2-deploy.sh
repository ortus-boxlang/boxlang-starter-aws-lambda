#!/bin/bash
set -eo pipefail

# Load configuration if available
if [ -f "config.local.env" ]; then
    echo "📝 Loading configuration from config.local.env"
    export $(grep -v '^#' config.local.env | xargs)
elif [ -f "config.env" ]; then
    echo "📝 Loading default configuration from config.env"
    export $(grep -v '^#' config.env | xargs)
fi

# Get bucket name from file or environment
if [ -f "bucket-name.txt" ]; then
    ARTIFACT_BUCKET=$(cat bucket-name.txt)
elif [ "$AWS_LAMBDA_BUCKET" ]; then
    ARTIFACT_BUCKET="$AWS_LAMBDA_BUCKET"
else
    echo "❌ Error: No bucket name found. Please run 1-create-bucket.sh first or set AWS_LAMBDA_BUCKET environment variable."
    exit 1
fi

# Set stack name from environment or use default
STACK_NAME=${STACK_NAME:-"boxlang-lambda-stack"}

# Set Lambda configuration from environment or use defaults
LAMBDA_MEMORY=${LAMBDA_MEMORY:-128}
LAMBDA_TIMEOUT=${LAMBDA_TIMEOUT:-15}
ENVIRONMENT=${ENVIRONMENT:-"dev"}

TEMPLATE=template.yml
if [ $1 ]
then
  echo "🏗️ Building with Gradle..."
  gradle build -i
fi

# Pick the ZIP the build produced:
#   BRANCH=main ./gradlew buildLambdaZip  -> boxlang-aws-project-<version>.zip           (release)
#   ./gradlew buildLambdaZip              -> boxlang-aws-project-<version>-snapshot.zip  (development)
# A release ZIP wins if both exist. Override with DEPLOY_ZIP=/path/to/file.zip
DIST=../build/distributions
if [ -n "$DEPLOY_ZIP" ]; then
    ZIP_FILE="$DEPLOY_ZIP"
else
    ZIP_FILE=$(ls $DIST/boxlang-aws-project-*.zip 2>/dev/null | grep -v -- '-snapshot\.zip$' | head -n 1 || true)
    if [ -z "$ZIP_FILE" ]; then
        ZIP_FILE=$(ls $DIST/boxlang-aws-project-*-snapshot.zip 2>/dev/null | head -n 1 || true)
    fi
fi

if [ -z "$ZIP_FILE" ] || [ ! -f "$ZIP_FILE" ]; then
    echo "❌ Error: No deployment ZIP found in build/distributions."
    echo "   Run './gradlew buildLambdaZip' (development) or 'BRANCH=main ./gradlew buildLambdaZip' (release) first."
    exit 1
fi

case "$ZIP_FILE" in
    *-snapshot.zip) echo "🧪 Deploying development build: $(basename "$ZIP_FILE")" ;;
    *)              echo "🏷️  Deploying release build: $(basename "$ZIP_FILE")" ;;
esac

# Point a temporary copy of the template at the ZIP we found. template.yml stays untouched.
GENERATED_TEMPLATE=template.generated.yml
sed "s|CodeUri: .*|CodeUri: $ZIP_FILE|" $TEMPLATE > $GENERATED_TEMPLATE

echo "📦 Packaging CloudFormation template..."
aws cloudformation package --template-file $GENERATED_TEMPLATE --s3-bucket $ARTIFACT_BUCKET --output-template-file out.yml
rm -f $GENERATED_TEMPLATE

echo "🚀 Deploying to AWS CloudFormation stack: $STACK_NAME"
echo "⚙️  Lambda Memory: ${LAMBDA_MEMORY}MB, Timeout: ${LAMBDA_TIMEOUT}s, Environment: $ENVIRONMENT"

aws cloudformation deploy \
    --template-file out.yml \
    --stack-name $STACK_NAME \
    --capabilities CAPABILITY_NAMED_IAM \
    --parameter-overrides \
        LambdaMemorySize=$LAMBDA_MEMORY \
        LambdaTimeout=$LAMBDA_TIMEOUT \
        Environment=$ENVIRONMENT
